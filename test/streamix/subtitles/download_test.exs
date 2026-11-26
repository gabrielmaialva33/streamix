defmodule Streamix.Subtitles.DownloadTest do
  use ExUnit.Case, async: true
  alias Streamix.Subtitles.Download

  test "subtitle redirects cannot reach private addresses" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "http://127.0.0.1/sub.srt")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert {:error, :unsafe_url} =
             Download.fetch("https://93.184.216.34/sub.srt", plug: {Req.Test, __MODULE__})

    Req.Test.verify!(__MODULE__)
  end

  test "relative redirects retain the public origin and return subtitle bytes" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_resp_header("location", "/final.srt") |> Plug.Conn.send_resp(302, "")
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.host == "93.184.216.34"
      assert conn.request_path == "/final.srt"
      Plug.Conn.send_resp(conn, 200, "synthetic subtitle")
    end)

    assert {:ok, "synthetic subtitle"} =
             Download.fetch("https://93.184.216.34/sub.srt", plug: {Req.Test, __MODULE__})

    Req.Test.verify!(__MODULE__)
  end
end
