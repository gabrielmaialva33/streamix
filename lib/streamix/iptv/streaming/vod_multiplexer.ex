defmodule Streamix.Iptv.Streaming.VodMultiplexer do
  @moduledoc """
  Serves VOD by fanning fixed-size blocks out to any number of viewers.

  `StreamMultiplexer` shares one live connection between subscribers reading
  the same position. VOD cannot work that way — viewers seek independently —
  so the unit of sharing here is the block, not the connection:

    * a viewer's `Range` is mapped onto fixed-size blocks;
    * a block already on disk is served without touching the provider;
    * a block being downloaded is awaited, so concurrent viewers collapse
      onto one upstream request (`BlockFetcher`);
    * only a genuine miss spends a `ProviderRuntime` lease.

  The result is that upstream cost scales with *distinct blocks*, not with
  viewers: the provider's `max_connections` stops being a ceiling on how many
  people can watch.
  """

  alias Plug.Conn
  alias Streamix.Iptv.Streaming.{ProviderRuntime, StreamErrors}
  alias Streamix.Iptv.Streaming.VodMultiplexer.{BlockFetcher, BlockStore}
  alias Streamix.SafeLog

  require Logger

  @default_block_size 4 * 1_024 * 1_024
  @default_readahead_blocks 1
  @max_readahead_blocks 3
  # Window served for an open-ended range. Large enough to carry a faststart
  # `moov` plus the first seconds of playback in one response, small enough
  # that the provider slot is not held for the whole movie.
  @default_open_range_window_bytes 16 * 1_024 * 1_024
  # Longest gap tolerated between two pieces of a block in flight. The fetcher
  # gives up on its own by its 25 s deadline, so this only fires if it died
  # without saying so.
  @stall_timeout 28_000
  # How long a viewer waits for a provider connection before giving up. The
  # connections are usually held by this same viewer's readahead, or by blocks
  # left behind by a seek, and each comes back within one block's download.
  @default_slot_wait_ms 10_000
  # Longer than a failed `BlockFetcher` lingers, so a retry gets a new attempt.
  @slot_retry_ms 250
  # The provider's own refusal is remembered for a few seconds upstream of here.
  @rate_limit_retry_ms 1_000

  @doc "Size of one cache block, in bytes."
  @spec block_size() :: pos_integer()
  def block_size do
    Application.get_env(:streamix, :vod_block_size_bytes, @default_block_size)
  end

  @doc """
  Stable identity for a piece of content.

  Signed URLs carry per-session tokens, so they cannot key a shared cache.
  Provider plus content id is stable across viewers and sessions; without
  them we fall back to hashing the URL, which still dedupes concurrent
  viewers of the very same link.
  """
  @spec content_key(keyword()) :: String.t()
  def content_key(opts) do
    provider_id = Keyword.get(opts, :provider_id)
    content_id = Keyword.get(opts, :content_id)
    media_type = Keyword.get(opts, :media_type, "movie")

    if is_integer(provider_id) and is_integer(content_id) do
      "p#{provider_id}:#{media_type}:#{content_id}"
    else
      digest =
        :sha256
        |> :crypto.hash(Keyword.get(opts, :url, ""))
        |> Base.url_encode64(padding: false)

      "url:#{digest}"
    end
  end

  @doc """
  Parses a `Range` request header into `{start, end}`.

  `end` is `:eof` for the open-ended form. Honouring the requested end is not
  optional: answering `bytes 0-1813051485/1813051486` to a client that asked
  for `bytes=0-1048575` breaks the HTTP contract, and players respond by
  discarding the response and showing a black screen.

  Only the single-range forms players actually send are understood; anything
  else is treated as a request for the whole resource.
  """
  @spec parse_range(String.t() | nil) :: {non_neg_integer(), non_neg_integer() | :eof}
  def parse_range(nil), do: {0, :eof}

  def parse_range(header) when is_binary(header) do
    case Regex.run(~r/^bytes=(\d+)-(\d*)$/, String.trim(header)) do
      [_, start, ""] -> {String.to_integer(start), :eof}
      [_, start, finish] -> {String.to_integer(start), String.to_integer(finish)}
      _ -> {0, :eof}
    end
  end

  @doc """
  Start offset of a `Range` header.

  Kept for callers that only care where playback resumes.
  """
  @spec parse_range_start(String.t() | nil) :: non_neg_integer()
  def parse_range_start(header), do: header |> parse_range() |> elem(0)

  @doc """
  Maps a byte span onto the blocks covering it.

  Each entry is `{block_index, offset_within_block, length}` — the offset
  matters only for the first block, where the viewer may start mid-block.
  """
  @spec blocks_for(non_neg_integer(), non_neg_integer(), pos_integer()) ::
          [{non_neg_integer(), non_neg_integer(), pos_integer()}]
  def blocks_for(range_start, range_end, block_size)
      when range_end >= range_start and block_size > 0 do
    first_index = div(range_start, block_size)
    last_index = div(range_end, block_size)

    Enum.map(first_index..last_index//1, fn index ->
      block_start = index * block_size
      block_end = block_start + block_size - 1
      from = max(range_start, block_start)
      to = min(range_end, block_end)

      {index, from - block_start, to - from + 1}
    end)
  end

  def blocks_for(_range_start, _range_end, _block_size), do: []

  @doc """
  Streams `url` to `conn` through the block cache.

  Bytes reach the viewer as they arrive from the provider: the `206` goes out
  as soon as the first block's upstream response reveals the resource length,
  and every block is relayed while it downloads rather than after. A cached
  block is served straight from disk.

  Falls back to the caller's `on_miss` function when the multiplexer cannot
  serve the request — a provider with no free slot, or an upstream that does
  not support ranges — so playback degrades to the direct proxy instead of
  failing.
  """
  @spec pipe(Conn.t(), String.t(), keyword(), (Conn.t() -> Conn.t())) :: Conn.t()
  def pipe(conn, url, opts, on_miss) do
    key = content_key(Keyword.put(opts, :url, url))

    {range_start, requested_end} =
      conn |> Conn.get_req_header("range") |> List.first() |> parse_range()

    size = block_size()
    first_index = div(range_start, size)

    case open_block(key, first_index, url, opts) do
      {:ok, source, total_size} when is_integer(total_size) ->
        deliver(
          conn,
          key,
          url,
          opts,
          {range_start, requested_end},
          total_size,
          {first_index, source}
        )

      {:ok, source, _unknown} ->
        close_source(source)
        Logger.warning("[VodMux] upstream did not report a length; using the direct proxy")
        on_miss.(conn)

      {:error, reason} ->
        Logger.warning("[VodMux] block miss: #{SafeLog.redact_inspect(reason)}")
        on_miss.(conn)
    end
  end

  defp deliver(
         conn,
         key,
         url,
         opts,
         {range_start, requested_end},
         total_size,
         {first_index, first_source}
       ) do
    if range_start >= total_size do
      close_source(first_source)
      StreamErrors.halt(conn, :upstream_not_found)
    else
      range_end = resolve_range_end(requested_end, range_start, total_size)
      size = block_size()

      conn = send_range_headers(conn, range_start, range_end, total_size)
      blocks = blocks_for(range_start, range_end, size)

      # Readahead is bounded by the resource, not by this request: players ask
      # for a bounded range and immediately come back for the next one, which
      # is exactly the block worth warming.
      last_index = div(total_size - 1, size)

      Enum.reduce_while(
        blocks,
        conn,
        &write_next_block(&1, &2, {key, url, opts, last_index}, {first_index, first_source})
      )
    end
  end

  # A client asking past the end still gets a valid response bounded by the
  # resource, which is what `Content-Range` has to advertise.
  #
  # An open range (`bytes=0-`, or no Range at all) literally asks for the rest
  # of the file, and players send exactly that to start playback. Honouring it
  # to the letter commits this response — and the provider slot behind it — to
  # streaming the entire movie, so two viewers are enough to exhaust an account
  # that allows a handful of connections. Serving a window instead keeps the
  # slot turning over; the player simply asks for the next range, which is the
  # same thing it already does for a bounded request.
  defp resolve_range_end(:eof, range_start, total_size) do
    min(range_start + open_range_window_bytes() - 1, total_size - 1)
  end

  defp resolve_range_end(requested_end, _range_start, total_size),
    do: min(requested_end, total_size - 1)

  defp open_range_window_bytes do
    Application.get_env(:streamix, :vod_open_range_window_bytes, @default_open_range_window_bytes)
  end

  # The first block was already opened to learn the resource length, so it is
  # threaded through instead of being opened twice.
  defp write_next_block(
         {index, offset, length},
         conn,
         {key, url, opts, last_index},
         {first_index, first_source}
       ) do
    source =
      if index == first_index do
        {:ok, first_source}
      else
        with {:ok, source, _total_size} <- open_block(key, index, url, opts), do: {:ok, source}
      end

    # Warm the next block while this one is still being written to the socket,
    # so the viewer does not stall for a full round trip at every block
    # boundary.
    prefetch_next(key, index, url, opts, last_index)

    write_block(conn, source, offset, length)
  end

  defp prefetch_next(key, index, url, opts, last_index) do
    Enum.each(1..readahead_blocks(Keyword.get(opts, :provider_id))//1, fn ahead ->
      next_index = index + ahead

      if next_index <= last_index do
        size = block_size()
        range_start = next_index * size

        BlockFetcher.prefetch({key, next_index},
          url: url,
          domain_policy: Keyword.get(opts, :domain_policy),
          provider_id: Keyword.get(opts, :provider_id),
          range_start: range_start,
          range_end: range_start + size - 1
        )
      end
    end)
  end

  @doc "How many blocks ahead of the current one to warm, at least."
  @spec readahead_blocks() :: non_neg_integer()
  def readahead_blocks do
    Application.get_env(:streamix, :vod_readahead_blocks, @default_readahead_blocks)
  end

  @doc """
  How many blocks ahead to warm for `provider_id`.

  A provider CDN measured at ~2.4 s to answer each range and ~12 Mbit/s per
  connection takes ~5.2 s to deliver a 4 MiB block — under 4 s of an
  8 Mbit/s movie. One block of readahead therefore falls behind playback,
  while ranges in parallel scale (three at once ran at full speed). The
  provider's measured VOD latency (recorded by BlockFetcher) raises the
  configured readahead to two or three blocks; a configured 0 still turns
  prefetching off.
  """
  @spec readahead_blocks(integer() | nil) :: non_neg_integer()
  def readahead_blocks(provider_id) do
    case readahead_blocks() do
      0 -> 0
      configured -> min(max(configured, latency_readahead(provider_id)), @max_readahead_blocks)
    end
  end

  defp latency_readahead(provider_id) when is_integer(provider_id) do
    case ProviderRuntime.snapshot(provider_id) do
      %{dimensions: %{vod: %{ewma_latency_ms: ms}}} when is_number(ms) and ms >= 1_500 -> 3
      %{dimensions: %{vod: %{ewma_latency_ms: ms}}} when is_number(ms) and ms >= 700 -> 2
      _unknown_or_fast -> 1
    end
  end

  defp latency_readahead(_provider_id), do: 1

  defp write_block(conn, {:ok, {:body, body}}, offset, length) do
    slice = binary_slice(body, offset, length)

    if slice == "" do
      {:halt, conn}
    else
      case Conn.chunk(conn, slice) do
        {:ok, conn} -> {:cont, conn}
        {:error, _reason} -> {:halt, conn}
      end
    end
  end

  defp write_block(conn, {:ok, {:stream, ref, received}}, offset, length) do
    relay(conn, ref, {0, offset, offset + length}, received)
  end

  defp write_block(conn, {:error, reason}, _offset, _length) do
    stop_after_block_error(conn, reason)
  end

  # Relays one in-flight block: `position` is how far into the block the
  # bytes seen so far reach, and only the part of each chunk that falls inside
  # `[from, to)` is written.
  defp relay(conn, ref, {position, from, to}, chunk) do
    chunk_end = position + byte_size(chunk)

    case write_span(conn, chunk, position, from, to) do
      {:ok, conn} when chunk_end >= to ->
        BlockFetcher.unsubscribe(ref)
        {:cont, conn}

      {:ok, conn} ->
        await_chunk(conn, ref, {chunk_end, from, to})

      {:error, _reason} ->
        BlockFetcher.unsubscribe(ref)
        {:halt, conn}
    end
  end

  defp await_chunk(conn, ref, span) do
    receive do
      {:vod_block, ^ref, {:data, chunk}} ->
        relay(conn, ref, span, chunk)

      {:vod_block, ^ref, {:head, _total_size}} ->
        await_chunk(conn, ref, span)

      {:vod_block, ^ref, {:done, _total_size}} ->
        # The block ended before the bytes this response promised; the
        # `Content-Range` already sent cannot be honoured any more.
        BlockFetcher.unsubscribe(ref)
        stop_after_block_error(conn, :short_block)

      {:vod_block, ^ref, {:error, reason}} ->
        BlockFetcher.unsubscribe(ref)
        stop_after_block_error(conn, reason)
    after
      @stall_timeout ->
        BlockFetcher.unsubscribe(ref)
        stop_after_block_error(conn, :block_timeout)
    end
  end

  defp write_span(conn, chunk, position, from, to) do
    span_start = max(from, position)
    span_end = min(to, position + byte_size(chunk))

    if span_end > span_start do
      Conn.chunk(conn, binary_part(chunk, span_start - position, span_end - span_start))
    else
      {:ok, conn}
    end
  end

  defp stop_after_block_error(conn, reason) do
    Logger.warning(
      "[VodMux] stopping stream after block error: #{SafeLog.redact_inspect(reason)}"
    )

    {:halt, conn}
  end

  defp send_range_headers(conn, range_start, range_end, total_size) do
    conn
    |> Conn.put_resp_header("content-range", "bytes #{range_start}-#{range_end}/#{total_size}")
    |> Conn.put_resp_header("accept-ranges", "bytes")
    |> Conn.put_resp_header("content-type", "video/mp4")
    |> Conn.put_resp_header("cache-control", "no-cache, no-store")
    |> Conn.put_resp_header("access-control-allow-origin", "*")
    |> Conn.put_resp_header(
      "access-control-expose-headers",
      "Content-Length, Content-Range, Accept-Ranges"
    )
    |> Conn.send_chunked(206)
  end

  # Opens a block for reading: `{:body, binary}` when it is on disk or the
  # fetcher already finished, `{:stream, ref, received}` while it is still
  # downloading. The resource length comes back with it — for a block in
  # flight, as soon as the upstream's response headers arrive.
  #
  # Waits when every provider connection is taken. Giving up at once cut the
  # response short of the bytes it had promised, which `<video>` treats as a
  # fatal network error in the middle of the movie.
  defp open_block(key, index, url, opts) do
    wait_ms = Application.get_env(:streamix, :vod_slot_wait_ms, @default_slot_wait_ms)
    open_block(key, index, url, opts, System.monotonic_time(:millisecond) + wait_ms)
  end

  defp open_block(key, index, url, opts, deadline) do
    result = try_open_block(key, index, url, opts)
    retry_ms = slot_retry_ms(result)

    if retry_ms && System.monotonic_time(:millisecond) + retry_ms < deadline do
      Process.sleep(retry_ms)
      open_block(key, index, url, opts, deadline)
    else
      result
    end
  end

  defp slot_retry_ms({:error, :capacity_exhausted}), do: @slot_retry_ms
  defp slot_retry_ms({:error, {:unexpected_status, 429}}), do: @rate_limit_retry_ms
  defp slot_retry_ms(_result), do: nil

  defp try_open_block(key, index, url, opts) do
    block_key = {key, index}

    case BlockStore.read(block_key) do
      {:ok, body} ->
        {:ok, {:body, body}, BlockStore.total_size(key)}

      :miss ->
        size = block_size()
        range_start = index * size

        fetch_opts = [
          url: url,
          domain_policy: Keyword.get(opts, :domain_policy),
          provider_id: Keyword.get(opts, :provider_id),
          range_start: range_start,
          range_end: range_start + size - 1
        ]

        block_key
        |> BlockFetcher.subscribe(fetch_opts)
        |> opened(block_key, key)
    end
  end

  defp opened({:streaming, ref, %{total_size: nil, data: received}}, _block_key, _key) do
    await_head(ref, received)
  end

  defp opened({:streaming, ref, %{total_size: total_size, data: received}}, _block_key, _key),
    do: {:ok, {:stream, ref, received}, total_size}

  defp opened({:finished, {:ok, %{body: body, total_size: total_size}}}, _block_key, _key),
    do: {:ok, {:body, body}, total_size}

  defp opened({:finished, {:error, reason}}, _block_key, _key), do: {:error, reason}

  # A fetcher that finished and was reaped between our lookup and our call has
  # still done the work — the bytes are on disk.
  defp opened({:error, :fetcher_gone}, block_key, key) do
    case BlockStore.read(block_key) do
      {:ok, body} -> {:ok, {:body, body}, BlockStore.total_size(key)}
      :miss -> {:error, :fetcher_gone}
    end
  end

  defp opened({:error, reason}, _block_key, _key), do: {:error, reason}

  defp await_head(ref, received) do
    receive do
      {:vod_block, ^ref, {:head, total_size}} ->
        {:ok, {:stream, ref, received}, total_size}

      {:vod_block, ^ref, {:done, total_size}} ->
        BlockFetcher.unsubscribe(ref)
        {:ok, {:body, received}, total_size}

      {:vod_block, ^ref, {:error, reason}} ->
        BlockFetcher.unsubscribe(ref)
        {:error, reason}
    after
      @stall_timeout ->
        BlockFetcher.unsubscribe(ref)
        {:error, :block_timeout}
    end
  end

  defp close_source({:stream, ref, _received}), do: BlockFetcher.unsubscribe(ref)
  defp close_source(_source), do: :ok
end
