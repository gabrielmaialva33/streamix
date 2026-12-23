defmodule Streamix.Iptv.Streaming.VodMultiplexerTest do
  use ExUnit.Case, async: false

  import Plug.Test

  alias Ecto.Adapters.SQL.Sandbox
  alias Streamix.Iptv.ProviderCapabilities
  alias Streamix.Iptv.Streaming.ProviderRuntime
  alias Streamix.Iptv.Streaming.VodMultiplexer
  alias Streamix.Iptv.Streaming.VodMultiplexer.BlockStore

  @block_size 1_024
  @body_size 4_096

  setup do
    cache_dir =
      Path.join(System.tmp_dir!(), "streamix-vod-test-#{System.unique_integer([:positive])}")

    previous_block_size = Application.get_env(:streamix, :vod_block_size_bytes)
    previous_cache_dir = Application.get_env(:streamix, :vod_cache_dir)

    Application.put_env(:streamix, :vod_block_size_bytes, @block_size)
    Application.put_env(:streamix, :vod_cache_dir, cache_dir)

    BlockStore.reset()
    ProviderRuntime.reset()

    on_exit(fn ->
      BlockStore.reset()
      ProviderRuntime.reset()
      File.rm_rf(cache_dir)

      restore(:vod_block_size_bytes, previous_block_size)
      restore(:vod_cache_dir, previous_cache_dir)
    end)

    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:streamix, key)
  defp restore(key, value), do: Application.put_env(:streamix, key, value)

  describe "block math" do
    test "maps an aligned range onto whole blocks" do
      assert VodMultiplexer.blocks_for(0, 2047, 1_024) == [{0, 0, 1_024}, {1, 0, 1_024}]
    end

    test "keeps the offset of a range starting mid-block" do
      assert VodMultiplexer.blocks_for(1_500, 2_047, 1_024) == [{1, 476, 548}]
    end

    test "clamps the final block to the requested end" do
      assert [{0, 0, 1_024}, {1, 0, 100}] = VodMultiplexer.blocks_for(0, 1_123, 1_024)
    end

    test "returns nothing for an inverted range" do
      assert VodMultiplexer.blocks_for(100, 50, 1_024) == []
    end
  end

  describe "parse_range/1" do
    test "reads open-ended and closed ranges" do
      assert VodMultiplexer.parse_range("bytes=1500-") == {1_500, :eof}
      assert VodMultiplexer.parse_range("bytes=0-1023") == {0, 1_023}
    end

    test "falls back to the whole resource" do
      assert VodMultiplexer.parse_range(nil) == {0, :eof}
      assert VodMultiplexer.parse_range("garbage") == {0, :eof}
      assert VodMultiplexer.parse_range("bytes=-500") == {0, :eof}
    end

    test "parse_range_start/1 still reports where playback resumes" do
      assert VodMultiplexer.parse_range_start("bytes=1500-") == 1_500
      assert VodMultiplexer.parse_range_start("bytes=0-1023") == 0
    end
  end

  describe "content_key/1" do
    test "is stable for the same content regardless of the signed URL" do
      first = VodMultiplexer.content_key(provider_id: 3, content_id: 42, url: "http://a/one")
      second = VodMultiplexer.content_key(provider_id: 3, content_id: 42, url: "http://b/two")

      assert first == second
    end

    test "separates content types and providers" do
      movie = VodMultiplexer.content_key(provider_id: 3, content_id: 42, media_type: "movie")
      episode = VodMultiplexer.content_key(provider_id: 3, content_id: 42, media_type: "episode")
      other = VodMultiplexer.content_key(provider_id: 4, content_id: 42, media_type: "movie")

      assert movie != episode
      assert movie != other
    end

    test "falls back to the URL when there is no content context" do
      assert "url:" <> _ = VodMultiplexer.content_key(url: "http://example.test/movie.mp4")
    end
  end

  describe "an open-ended range" do
    setup do
      counter = :counters.new(1, [:atomics])
      {:ok, port} = start_stub(counter)

      %{counter: counter, url: "http://127.0.0.1:#{port}/movie.mp4"}
    end

    test "is answered with a window instead of the whole resource", %{url: url} do
      previous = Application.get_env(:streamix, :vod_open_range_window_bytes)
      Application.put_env(:streamix, :vod_open_range_window_bytes, @block_size)

      on_exit(fn ->
        if previous do
          Application.put_env(:streamix, :vod_open_range_window_bytes, previous)
        else
          Application.delete_env(:streamix, :vod_open_range_window_bytes)
        end
      end)

      # `bytes=0-` is what a <video> element sends to start playback. Serving
      # it to the letter pins the provider slot for the entire movie, which is
      # what let two viewers exhaust the account.
      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-")
        |> pipe(url, provider_id: 7_010, content_id: 1)

      assert conn.status == 206
      assert byte_size(conn.resp_body) == @block_size

      assert Plug.Conn.get_resp_header(conn, "content-range") == [
               "bytes 0-#{@block_size - 1}/#{@body_size}"
             ]
    end

    test "keeps the window relative to where the player seeked to", %{url: url} do
      previous = Application.get_env(:streamix, :vod_open_range_window_bytes)
      Application.put_env(:streamix, :vod_open_range_window_bytes, @block_size)

      on_exit(fn ->
        if previous do
          Application.put_env(:streamix, :vod_open_range_window_bytes, previous)
        else
          Application.delete_env(:streamix, :vod_open_range_window_bytes)
        end
      end)

      offset = @block_size

      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=#{offset}-")
        |> pipe(url, provider_id: 7_011, content_id: 1)

      assert conn.status == 206

      assert Plug.Conn.get_resp_header(conn, "content-range") == [
               "bytes #{offset}-#{offset + @block_size - 1}/#{@body_size}"
             ]
    end
  end

  describe "a provider that stops sending bytes" do
    setup do
      previous = Application.get_env(:streamix, :vod_block_deadline_ms)
      Application.put_env(:streamix, :vod_block_deadline_ms, 300)

      on_exit(fn ->
        if previous do
          Application.put_env(:streamix, :vod_block_deadline_ms, previous)
        else
          Application.delete_env(:streamix, :vod_block_deadline_ms)
        end
      end)

      :ok
    end

    test "gives the provider slot back instead of holding it forever" do
      {:ok, port} = start_stalling_stub()
      url = "http://127.0.0.1:#{port}/stalled.mp4"
      provider_id = 9_100

      ProviderRuntime.put_capabilities(
        provider_id,
        struct!(ProviderCapabilities,
          authenticated?: true,
          active?: true,
          max_connections: 1
        )
      )

      conn = pipe(conn(:get, "/proxy"), url, provider_id: provider_id, content_id: 1)

      # Whatever the viewer ends up being told, the slot must not stay leased:
      # with max_connections at 1, a stranded lease locks every later viewer
      # out of the provider entirely — including this viewer's own retry.
      assert conn.state in [:sent, :chunked, :file]
      assert %{capacity: %{leased_connections: 0}} = ProviderRuntime.snapshot(provider_id)
    end
  end

  describe "remembering the resource length across restarts" do
    test "recovers a persisted total size after the in-memory index is gone" do
      content_key = "url:http://example.test/restart.mp4"

      BlockStore.put_total_size(content_key, 2_963_452_723)
      assert BlockStore.total_size(content_key) == 2_963_452_723

      # A deploy restarts the app: ETS starts empty while the cache volume
      # survives. Losing the length here is what makes an already-cached
      # movie stop playing, because the multiplexer can no longer answer a
      # 206 and falls back to the length-less direct proxy.
      :ets.delete_all_objects(BlockStore.Meta)

      assert BlockStore.total_size(content_key) == 2_963_452_723
    end

    test "reports no length for content it never saw" do
      assert BlockStore.total_size("url:http://example.test/never-seen.mp4") == nil
    end

    test "reset clears the persisted length too" do
      content_key = "url:http://example.test/wiped.mp4"
      BlockStore.put_total_size(content_key, 1_234)

      BlockStore.reset()

      assert BlockStore.total_size(content_key) == nil
    end
  end

  describe "serving through the block cache" do
    setup do
      counter = :counters.new(1, [:atomics])
      {:ok, port} = start_stub(counter)

      %{counter: counter, url: "http://127.0.0.1:#{port}/movie.mp4"}
    end

    test "serves a full stream and reports the real length", %{url: url, counter: counter} do
      conn = pipe(conn(:get, "/proxy"), url, provider_id: 7_001, content_id: 1)

      assert conn.status == 206
      assert byte_size(conn.resp_body) == @body_size
      assert conn.resp_body == expected_body()

      assert Plug.Conn.get_resp_header(conn, "content-range") == [
               "bytes 0-#{@body_size - 1}/#{@body_size}"
             ]

      assert :counters.get(counter, 1) == div(@body_size, @block_size)
    end

    test "honours a mid-block Range", %{url: url} do
      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=1500-")
        |> pipe(url, provider_id: 7_002, content_id: 2)

      assert conn.status == 206
      assert conn.resp_body == binary_slice(expected_body(), 1_500, @body_size - 1_500)

      assert Plug.Conn.get_resp_header(conn, "content-range") == [
               "bytes 1500-#{@body_size - 1}/#{@body_size}"
             ]
    end

    test "answers a closed Range with exactly the bytes requested", %{url: url} do
      # Players probe with a bounded range. Promising the whole file in
      # Content-Range when 1 KiB was asked for breaks the HTTP contract, and
      # the player reacts by dropping the response — a black screen.
      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-1023")
        |> pipe(url, provider_id: 7_010, content_id: 10)

      assert conn.status == 206
      assert byte_size(conn.resp_body) == 1_024
      assert conn.resp_body == binary_slice(expected_body(), 0, 1_024)
      assert Plug.Conn.get_resp_header(conn, "content-range") == ["bytes 0-1023/#{@body_size}"]
    end

    test "answers a closed Range that spans several blocks", %{url: url} do
      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=1500-3000")
        |> pipe(url, provider_id: 7_011, content_id: 11)

      assert conn.status == 206
      assert byte_size(conn.resp_body) == 1_501
      assert conn.resp_body == binary_slice(expected_body(), 1_500, 1_501)
      assert Plug.Conn.get_resp_header(conn, "content-range") == ["bytes 1500-3000/#{@body_size}"]
    end

    test "clamps a Range that runs past the end of the resource", %{url: url} do
      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-999999")
        |> pipe(url, provider_id: 7_012, content_id: 12)

      assert conn.status == 206
      assert byte_size(conn.resp_body) == @body_size

      assert Plug.Conn.get_resp_header(conn, "content-range") == [
               "bytes 0-#{@body_size - 1}/#{@body_size}"
             ]
    end

    test "warms the following block while the current one is being written", %{url: url} do
      opts = [provider_id: 7_013, content_id: 13]
      key = VodMultiplexer.content_key(opts ++ [url: url])

      # Only the first block is asked for, so without readahead nothing else
      # would ever be fetched.
      conn(:get, "/proxy")
      |> Plug.Conn.put_req_header("range", "bytes=0-1023")
      |> pipe(url, opts)

      assert warmed?(key, 1), "expected block 1 to have been prefetched"
    end

    test "warms more blocks ahead for a provider that is slow to answer", %{url: url} do
      opts = [provider_id: 7_015, content_id: 15]
      key = VodMultiplexer.content_key(opts ++ [url: url])
      for _sample <- 1..5, do: ProviderRuntime.record_success(7_015, :vod, 2_400)

      conn(:get, "/proxy")
      |> Plug.Conn.put_req_header("range", "bytes=0-1023")
      |> pipe(url, opts)

      for index <- 1..3, do: assert(warmed?(key, index), "expected block #{index} to be warm")
    end

    test "does not warm past the end of the resource", %{url: url} do
      opts = [provider_id: 7_014, content_id: 14]
      key = VodMultiplexer.content_key(opts ++ [url: url])

      pipe(conn(:get, "/proxy"), url, opts)

      # The resource is four blocks long, so there is no block 4 to warm.
      refute warmed?(key, 4)
    end

    test "a second viewer is served entirely from cache", %{url: url, counter: counter} do
      opts = [provider_id: 7_003, content_id: 3]

      first = pipe(conn(:get, "/proxy"), url, opts)
      upstream_after_first = :counters.get(counter, 1)

      second = pipe(conn(:get, "/proxy"), url, opts)

      assert first.resp_body == second.resp_body
      assert :counters.get(counter, 1) == upstream_after_first
    end

    test "concurrent viewers of one movie collapse onto a single upstream fetch per block",
         %{url: url, counter: counter} do
      opts = [provider_id: 7_004, content_id: 4]

      # One upstream connection is all that is allowed. Without block sharing
      # this is exactly the situation that answers everyone but the first
      # viewer with a 503.
      previous_ceiling = Application.get_env(:streamix, :vod_connection_ceiling)
      Application.put_env(:streamix, :vod_connection_ceiling, 1)
      on_exit(fn -> restore(:vod_connection_ceiling, previous_ceiling) end)

      ProviderRuntime.put_capabilities(7_004, %ProviderCapabilities{
        authenticated?: true,
        active?: true,
        max_connections: 1
      })

      responses =
        1..8
        |> Task.async_stream(fn _ -> pipe(conn(:get, "/proxy"), url, opts) end,
          max_concurrency: 8,
          timeout: 30_000
        )
        |> Enum.map(fn {:ok, conn} -> conn end)

      assert Enum.all?(responses, &(&1.status == 206))
      assert Enum.all?(responses, &(&1.resp_body == expected_body()))

      # Eight viewers, but the upstream only ever saw one request per block.
      assert :counters.get(counter, 1) == div(@body_size, @block_size)
    end

    test "falls back to the direct proxy when the provider has no free slot", %{url: url} do
      provider_id = 7_005

      # VOD capacity is governed by :vod_connection_ceiling, not by the limit
      # the provider reports, so exhausting it means pinning the ceiling.
      previous_ceiling = Application.get_env(:streamix, :vod_connection_ceiling)
      Application.put_env(:streamix, :vod_connection_ceiling, 1)
      Application.put_env(:streamix, :vod_slot_wait_ms, 0)

      on_exit(fn ->
        restore(:vod_connection_ceiling, previous_ceiling)
        Application.delete_env(:streamix, :vod_slot_wait_ms)
      end)

      ProviderRuntime.put_capabilities(provider_id, %ProviderCapabilities{
        authenticated?: true,
        active?: true,
        max_connections: 1
      })

      {:ok, held} = ProviderRuntime.acquire(provider_id, :vod)

      conn =
        VodMultiplexer.pipe(
          conn(:get, "/proxy"),
          url,
          [provider_id: provider_id, content_id: 5],
          fn conn -> Plug.Conn.send_resp(conn, 555, "fallback") end
        )

      assert conn.status == 555
      assert conn.resp_body == "fallback"

      ProviderRuntime.release(held)
    end
  end

  describe "waiting for a provider connection" do
    setup do
      previous = Application.get_env(:streamix, :vod_connection_ceiling)
      Application.put_env(:streamix, :vod_connection_ceiling, 1)
      on_exit(fn -> restore(:vod_connection_ceiling, previous) end)
    end

    test "a block needed now is served once the connection comes back" do
      {:ok, port} = start_stub(:counters.new(1, [:atomics]))
      {:ok, held} = ProviderRuntime.acquire(7_401, :vod)
      Process.send_after(self(), :release, 400)

      viewer =
        Task.async(fn ->
          pipe(conn(:get, "/proxy"), "http://127.0.0.1:#{port}/movie.mp4",
            provider_id: 7_401,
            content_id: 1
          )
        end)

      assert_receive :release, 2_000
      assert Task.yield(viewer, 0) == nil
      ProviderRuntime.release(held)

      # With one connection, the readahead competes with the viewer at every
      # block, and the whole movie still arrives.
      conn = Task.await(viewer, 10_000)
      assert conn.status == 206
      assert conn.resp_body == expected_body()
    end

    test "a provider that refuses one request too many is asked again" do
      requests = :counters.new(1, [:atomics])
      {:ok, port} = start_plug(__MODULE__.BusyPlug, requests: requests)

      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-#{@block_size - 1}")
        |> pipe("http://127.0.0.1:#{port}/busy.mp4", provider_id: 7_402, content_id: 1)

      assert conn.status == 206
      assert conn.resp_body == binary_part(expected_body(), 0, @block_size)
    end
  end

  describe "streaming a block while it downloads" do
    test "answers the viewer before the provider finishes sending the block" do
      {:ok, port} = start_plug(__MODULE__.HalfwayPlug, test: self())
      url = "http://127.0.0.1:#{port}/slow.mp4"

      # Built here so this process owns it and sees the response go out.
      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-#{@block_size - 1}")

      task = Task.async(fn -> pipe(conn, url, provider_id: 7_100, content_id: 1) end)

      # The provider has sent the length and half the block, and is holding
      # the rest back. Waiting for the whole block before answering is what
      # kept viewers of slow providers on a black screen.
      assert_receive {:halfway, stub}, 2_000
      assert_receive {:plug_conn, :sent}, 2_000

      send(stub, :finish)
      conn = Task.await(task)

      assert conn.status == 206
      assert conn.resp_body == binary_part(expected_body(), 0, @block_size)
    end

    test "resumes from the first missing byte when the provider drops the connection" do
      # No readahead, so every upstream request counted is for block 0.
      previous = Application.get_env(:streamix, :vod_readahead_blocks)
      Application.put_env(:streamix, :vod_readahead_blocks, 0)
      on_exit(fn -> restore(:vod_readahead_blocks, previous) end)

      requests = :counters.new(1, [:atomics])
      {:ok, port} = start_plug(__MODULE__.DroppingPlug, requests: requests)
      url = "http://127.0.0.1:#{port}/flaky.mp4"

      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-#{@block_size - 1}")
        |> pipe(url, provider_id: 7_101, content_id: 1)

      assert conn.status == 206
      assert conn.resp_body == binary_part(expected_body(), 0, @block_size)
      # One request that dropped, one that asked only for the missing bytes.
      assert :counters.get(requests, 1) == 2

      # The viewer can get the last byte before the fetcher has written the
      # block to disk; its answer to `:await` comes after the write.
      content_key = VodMultiplexer.content_key(provider_id: 7_101, content_id: 1)

      case Registry.lookup(Streamix.StreamRegistry, {:vod_block, content_key, 0}) do
        [{fetcher, _}] -> assert {:ok, _block} = GenServer.call(fetcher, :await)
        [] -> :ok
      end

      assert {:ok, _path} = BlockStore.lookup({content_key, 0})
    end
  end

  describe "warming a title's start before the play" do
    setup do
      owner = Sandbox.start_owner!(Streamix.Repo, shared: true)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
      :ok
    end

    test "a personal provider leaves no disk block or upstream warm-up request" do
      previous = Application.get_env(:streamix, :vod_multiplexer_enabled)
      Application.put_env(:streamix, :vod_multiplexer_enabled, true)
      on_exit(fn -> restore(:vod_multiplexer_enabled, previous) end)

      user = Streamix.AccountsFixtures.user_fixture()
      provider = Streamix.IptvFixtures.provider_fixture(user, %{visibility: :private})
      movie = Streamix.IptvFixtures.movie_fixture(provider)
      counter = :counters.new(1, [:atomics])
      {:ok, port} = start_stub(counter)
      url = "http://127.0.0.1:#{port}/private.mp4"

      opts = [
        provider_id: provider.id,
        content_id: movie.id,
        media_type: "movie",
        domain_policy: nil
      ]

      assert :ok = Streamix.Playback.warm_vod_start(url, opts)
      key = VodMultiplexer.content_key(Keyword.put(opts, :url, url))
      assert Registry.lookup(Streamix.StreamRegistry, {:vod_block, key, 0}) == []
      assert BlockStore.lookup({key, 0}) == :miss
      assert :counters.get(counter, 1) == 0
    end

    test "the first block is served from the cache the warm-up filled" do
      for {key, value} <- [vod_multiplexer_enabled: true, vod_readahead_blocks: 0] do
        previous = Application.get_env(:streamix, key)
        Application.put_env(:streamix, key, value)
        on_exit(fn -> restore(key, previous) end)
      end

      counter = :counters.new(1, [:atomics])
      {:ok, port} = start_stub(counter)
      url = "http://127.0.0.1:#{port}/movie.mp4"
      opts = [provider_id: 7_600, content_id: 60, media_type: "movie"]

      # No X-Domain policy for the stub; given explicitly so the provider is
      # not looked up.
      assert :ok = Streamix.Playback.warm_vod_start(url, [domain_policy: nil] ++ opts)

      key = VodMultiplexer.content_key(Keyword.put(opts, :url, url))

      case Registry.lookup(Streamix.StreamRegistry, {:vod_block, key, 0}) do
        [{fetcher, _}] -> assert {:ok, _block} = GenServer.call(fetcher, :await)
        [] -> :ok
      end

      assert :counters.get(counter, 1) == 1

      conn =
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-#{@block_size - 1}")
        |> pipe(url, opts)

      assert conn.status == 206
      assert conn.resp_body == binary_part(expected_body(), 0, @block_size)
      # The play itself asked the provider for nothing.
      assert :counters.get(counter, 1) == 1
    end
  end

  describe "readahead_blocks/1" do
    test "follows the provider's measured latency, within the configured bounds" do
      assert VodMultiplexer.readahead_blocks(nil) == 1
      assert VodMultiplexer.readahead_blocks(7_500) == 1

      for _sample <- 1..5, do: ProviderRuntime.record_success(7_501, :vod, 1_000)
      assert VodMultiplexer.readahead_blocks(7_501) == 2

      for _sample <- 1..5, do: ProviderRuntime.record_success(7_502, :vod, 3_000)
      assert VodMultiplexer.readahead_blocks(7_502) == 3

      previous = Application.get_env(:streamix, :vod_readahead_blocks)
      Application.put_env(:streamix, :vod_readahead_blocks, 0)
      on_exit(fn -> restore(:vod_readahead_blocks, previous) end)
      assert VodMultiplexer.readahead_blocks(7_502) == 0
    end
  end

  describe "evidence for choosing between providers" do
    test "a served block tells source selection how fast the provider answered" do
      counter = :counters.new(1, [:atomics])
      {:ok, port} = start_stub(counter)
      url = "http://127.0.0.1:#{port}/movie.mp4"

      conn(:get, "/proxy")
      |> Plug.Conn.put_req_header("range", "bytes=0-#{@block_size - 1}")
      |> pipe(url, provider_id: 7_300, content_id: 1)

      vod = ProviderRuntime.snapshot(7_300).dimensions.vod
      assert vod.successes >= 1
      assert is_number(vod.ewma_latency_ms)
    end

    test "a failing provider is recorded, a title it no longer has is not" do
      {:ok, port} = start_plug(__MODULE__.StatusPlug, [])

      for {provider_id, path} <- [{7_301, "/503.mp4"}, {7_302, "/404.mp4"}] do
        conn(:get, "/proxy")
        |> Plug.Conn.put_req_header("range", "bytes=0-#{@block_size - 1}")
        |> pipe("http://127.0.0.1:#{port}#{path}", provider_id: provider_id, content_id: 1)
      end

      assert ProviderRuntime.snapshot(7_301).dimensions.vod.failures >= 1
      assert ProviderRuntime.snapshot(7_302).dimensions.vod.failures == 0
    end
  end

  defmodule StatusPlug do
    @moduledoc false

    import Plug.Conn

    def init(opts), do: opts

    # The redirect resolver probes without a Range and must see media to
    # accept the URL; the block fetch carries a Range and gets the status.
    def call(conn, _opts) do
      case {get_req_header(conn, "range"), conn.request_path} do
        {[], _path} -> conn |> put_resp_content_type("video/mp4") |> send_resp(200, "media")
        {_range, "/503.mp4"} -> send_resp(conn, 503, "")
        {_range, "/404.mp4"} -> send_resp(conn, 404, "")
      end
    end
  end

  defp pipe(conn, url, opts) do
    VodMultiplexer.pipe(conn, url, opts, fn conn ->
      Plug.Conn.send_resp(conn, 555, "fallback")
    end)
  end

  # Readahead is dispatched synchronously while the current block is written,
  # so by the time `pipe/3` returns the fetcher either exists or has already
  # stored the block. No waiting required.
  defp warmed?(key, index) do
    fetching? = Registry.lookup(Streamix.StreamRegistry, {:vod_block, key, index}) != []

    fetching? or BlockStore.lookup({key, index}) != :miss
  end

  defp expected_body do
    for index <- 0..(@body_size - 1), into: <<>>, do: <<rem(index, 256)>>
  end

  defp start_stalling_stub do
    {:ok, server} =
      start_supervised({Bandit, plug: __MODULE__.StallingPlug, port: 0, startup_log: false},
        id: :stalling_stub
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    {:ok, port}
  end

  defmodule StallingPlug do
    @moduledoc false

    import Plug.Conn

    def init(opts), do: opts

    # Answers the headers so the connection looks healthy, then never sends
    # the body — the shape of a provider that accepts the request and then
    # trickles nothing. Finch's per-receive timeout never fires because the
    # socket stays open.
    def call(conn, _opts) do
      conn =
        conn
        |> put_resp_header("content-range", "bytes 0-4095/4096")
        |> put_resp_header("content-type", "video/mp4")
        |> send_chunked(206)

      # Hold the response open until the test lets go. The `after` clause is
      # only a safety net so a failing test cannot wedge the suite.
      receive do
        :release_stalled_request -> conn
      after
        2_000 -> conn
      end
    end
  end

  defp start_plug(plug, opts) do
    {:ok, server} =
      start_supervised({Bandit, plug: {plug, opts}, port: 0, startup_log: false}, id: plug)

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    {:ok, port}
  end

  defmodule HalfwayPlug do
    @moduledoc false

    import Plug.Conn

    @body_size 4_096

    def init(opts), do: opts

    # Sends the length and the first half of the requested range, then waits
    # for the test before sending the rest — a provider slower than the
    # viewer's patience.
    def call(conn, opts) do
      body = for index <- 0..(@body_size - 1), into: <<>>, do: <<rem(index, 256)>>

      case get_req_header(conn, "range") do
        ["bytes=" <> spec] ->
          [range_start, range_end] = spec |> String.split("-") |> Enum.map(&String.to_integer/1)
          slice = binary_part(body, range_start, range_end - range_start + 1)
          half = div(byte_size(slice), 2)

          conn =
            conn
            |> put_resp_header("content-range", "bytes #{range_start}-#{range_end}/#{@body_size}")
            |> send_chunked(206)

          {:ok, conn} = chunk(conn, binary_part(slice, 0, half))
          send(Keyword.fetch!(opts, :test), {:halfway, self()})

          receive do
            :finish -> :ok
          after
            2_000 -> :ok
          end

          {:ok, conn} = chunk(conn, binary_part(slice, half, byte_size(slice) - half))
          conn

        _ ->
          send_resp(conn, 200, body)
      end
    end
  end

  defmodule BusyPlug do
    @moduledoc false

    import Plug.Conn

    @body_size 4_096

    def init(opts), do: opts

    # Answers the first ranged request with 429, the way a panel does while the
    # account is at its connection limit.
    def call(conn, opts) do
      body = for index <- 0..(@body_size - 1), into: <<>>, do: <<rem(index, 256)>>
      requests = Keyword.fetch!(opts, :requests)

      with ["bytes=" <> spec] <- get_req_header(conn, "range"),
           :ok <- :counters.add(requests, 1, 1),
           true <- :counters.get(requests, 1) > 1 do
        [range_start, range_end] = spec |> String.split("-") |> Enum.map(&String.to_integer/1)

        conn
        |> put_resp_header("content-range", "bytes #{range_start}-#{range_end}/#{@body_size}")
        |> send_resp(206, binary_part(body, range_start, range_end - range_start + 1))
      else
        [] -> conn |> put_resp_content_type("video/mp4") |> send_resp(200, body)
        false -> send_resp(conn, 429, "")
      end
    end
  end

  defmodule DroppingPlug do
    @moduledoc false

    import Plug.Conn

    @body_size 4_096
    @dropped_after 300

    def init(opts), do: opts

    # The first ranged request sends a few hundred bytes and then the socket
    # dies, the way an overloaded provider sheds connections; every later
    # request is served normally.
    def call(conn, opts) do
      body = for index <- 0..(@body_size - 1), into: <<>>, do: <<rem(index, 256)>>

      case get_req_header(conn, "range") do
        ["bytes=" <> spec] ->
          requests = Keyword.fetch!(opts, :requests)
          :counters.add(requests, 1, 1)
          [range_start, range_end] = spec |> String.split("-") |> Enum.map(&String.to_integer/1)
          slice = binary_part(body, range_start, range_end - range_start + 1)

          conn =
            conn
            |> put_resp_header("content-range", "bytes #{range_start}-#{range_end}/#{@body_size}")
            |> send_chunked(206)

          if :counters.get(requests, 1) == 1 do
            {:ok, _conn} = chunk(conn, binary_part(slice, 0, @dropped_after))
            Process.exit(self(), :kill)
          end

          {:ok, conn} = chunk(conn, slice)
          conn

        _ ->
          send_resp(conn, 200, body)
      end
    end
  end

  defp start_stub(counter) do
    {:ok, server} =
      start_supervised(
        {Bandit, plug: {__MODULE__.RangePlug, counter: counter}, port: 0, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    {:ok, port}
  end

  defmodule RangePlug do
    @moduledoc false

    import Plug.Conn

    @body_size 4_096

    def init(opts), do: opts

    def call(conn, opts) do
      # Only range requests are counted: those are the block fetches the
      # multiplexer is meant to share. The redirect resolver also hits this
      # plug once per URL to walk the chain, which is not per-viewer work.
      if get_req_header(conn, "range") != [] do
        :counters.add(Keyword.fetch!(opts, :counter), 1, 1)
      end

      body = for index <- 0..(@body_size - 1), into: <<>>, do: <<rem(index, 256)>>

      case range(conn) do
        {:ok, range_start, range_end} when range_start < @body_size ->
          range_end = min(range_end, @body_size - 1)
          slice = binary_slice(body, range_start, range_end - range_start + 1)

          conn
          |> put_resp_header(
            "content-range",
            "bytes #{range_start}-#{range_end}/#{@body_size}"
          )
          |> put_resp_header("content-type", "video/mp4")
          |> send_resp(206, slice)

        {:ok, _range_start, _range_end} ->
          send_resp(conn, 416, "")

        :none ->
          send_resp(conn, 200, body)
      end
    end

    defp range(conn) do
      case get_req_header(conn, "range") do
        ["bytes=" <> spec | _] ->
          case String.split(spec, "-", parts: 2) do
            [range_start, ""] ->
              {:ok, String.to_integer(range_start), @body_size - 1}

            [range_start, range_end] ->
              {:ok, String.to_integer(range_start), String.to_integer(range_end)}

            _ ->
              :none
          end

        _ ->
          :none
      end
    end
  end
end
