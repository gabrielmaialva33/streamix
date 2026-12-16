defmodule Streamix.Iptv.Streaming.VodProxy.DeliveryWindow do
  @moduledoc """
  The absolute byte window a committed proxy response promised to the player.

  It is captured from the first upstream answer and kept on the conn, so a
  reconnect continues at `first + delivered` and stops at the same last byte.
  Counting from zero instead would splice another part of the file into the
  player's stream whenever the player had asked for a later range.
  """

  alias Plug.Conn

  @key :streamix_vod_window

  @doc "Remembers the window announced by the first response, before its headers are sent."
  @spec capture(Conn.t(), Conn.status(), [{String.t(), String.t()}]) :: Conn.t()
  def capture(conn, 206, upstream_headers) do
    Conn.put_private(conn, @key, content_range(upstream_headers) || requested_range(conn))
  end

  def capture(conn, _status, upstream_headers) do
    total = integer(header(upstream_headers, "content-length"))
    Conn.put_private(conn, @key, %{first: 0, last: total && total - 1, total: total})
  end

  @doc """
  The `Range` that continues this response after `delivered` bytes.

  `:fresh` means no response was committed yet, `:complete` that the whole
  window was delivered, and `:unknown` that no safe offset can be derived.
  """
  @spec resume(Conn.t(), non_neg_integer()) ::
          :fresh | :complete | :unknown | {:ok, String.t()}
  def resume(%Conn{state: :chunked} = conn, delivered) do
    case conn.private[@key] do
      nil -> :unknown
      %{first: first, last: nil} -> {:ok, "bytes=#{first + delivered}-"}
      %{first: first, last: last} when first + delivered > last -> :complete
      %{first: first, last: last} -> {:ok, "bytes=#{first + delivered}-#{last}"}
    end
  end

  def resume(_conn, _delivered), do: :fresh

  @doc """
  Whether a resumed 206 continues the committed window. A panel that omits
  `Content-Range` is trusted; one that names another offset or size is not.
  """
  @spec continues?(Conn.t(), non_neg_integer(), [{String.t(), String.t()}]) :: boolean()
  def continues?(conn, delivered, upstream_headers) do
    window = conn.private[@key]

    case content_range(upstream_headers) do
      nil ->
        true

      %{first: first, total: total} ->
        first == window.first + delivered and
          (is_nil(total) or is_nil(window.total) or total == window.total)
    end
  end

  defp content_range(headers) do
    with value when is_binary(value) <- header(headers, "content-range"),
         [_, first, last, total] <- Regex.run(~r/\Abytes\s+(\d+)-(\d+)\/(\d+|\*)\z/i, value) do
      %{first: integer(first), last: integer(last), total: integer(total)}
    else
      _ -> nil
    end
  end

  # Fallback for a 206 without Content-Range. A suffix range (`bytes=-500`)
  # has no absolute start, so it cannot be resumed.
  defp requested_range(conn) do
    with [value | _] <- Conn.get_req_header(conn, "range"),
         [_, first, last] <- Regex.run(~r/\Abytes=(\d+)-(\d*)\z/, value) do
      %{first: integer(first), last: integer(last), total: nil}
    else
      _ -> nil
    end
  end

  defp header(headers, name) do
    case List.keyfind(headers, name, 0) do
      {^name, value} -> value
      nil -> nil
    end
  end

  defp integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp integer(_value), do: nil
end
