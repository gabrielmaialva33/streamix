defmodule Streamix.Iptv.Streaming.VodProxy.DeliveryWindowTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Streamix.Iptv.Streaming.VodProxy.DeliveryWindow

  defp committed(range, status, headers) do
    conn = conn(:get, "/proxy")
    conn = if range, do: put_req_header(conn, "range", range), else: conn
    conn |> DeliveryWindow.capture(status, headers) |> send_chunked(status)
  end

  test "a response that was not committed starts fresh" do
    assert DeliveryWindow.resume(conn(:get, "/proxy"), 0) == :fresh
  end

  test "resume adds the delivered bytes to the first one and keeps the last" do
    conn =
      committed("bytes=1000000-1599999", 206, [
        {"content-range", "bytes 1000000-1599999/9000000"}
      ])

    assert DeliveryWindow.resume(conn, 0) == {:ok, "bytes=1000000-1599999"}
    assert DeliveryWindow.resume(conn, 100_000) == {:ok, "bytes=1100000-1599999"}
    assert DeliveryWindow.resume(conn, 600_000) == :complete
  end

  test "suffix and open ranges resume from the position the upstream announced" do
    for range <- ["bytes=-500", "bytes=500-"] do
      conn = committed(range, 206, [{"content-range", "bytes 500-999/1000"}])
      assert DeliveryWindow.resume(conn, 100) == {:ok, "bytes=600-999"}
    end
  end

  test "an upstream that ignored the range is resumed from the start of the file" do
    conn = committed("bytes=500-", 200, [{"content-length", "1000"}])
    assert DeliveryWindow.resume(conn, 100) == {:ok, "bytes=100-999"}
  end

  test "a 206 without Content-Range uses the requested range when it is absolute" do
    assert "bytes=500-" |> committed(206, []) |> DeliveryWindow.resume(10) ==
             {:ok, "bytes=510-"}

    assert "bytes=-500" |> committed(206, []) |> DeliveryWindow.resume(10) == :unknown
  end

  test "a resumed answer must continue at the expected byte of the same file" do
    conn = committed("bytes=500-", 206, [{"content-range", "bytes 500-999/1000"}])

    assert DeliveryWindow.continues?(conn, 100, [{"content-range", "bytes 600-999/1000"}])
    assert DeliveryWindow.continues?(conn, 100, [])
    refute DeliveryWindow.continues?(conn, 100, [{"content-range", "bytes 100-999/1000"}])
    refute DeliveryWindow.continues?(conn, 100, [{"content-range", "bytes 600-1999/2000"}])
  end
end
