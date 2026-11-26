defmodule Streamix.Hls.FetchTest do
  use ExUnit.Case, async: true
  alias Streamix.Hls.Fetch

  test "one-hop fetch refuses private redirects without requesting the private hop" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.host == "93.184.216.34"

      conn
      |> Plug.Conn.put_resp_header("location", "http://127.0.0.1/private")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert {:error, :unsafe_url} =
             Fetch.fetch("https://93.184.216.34/a", [],
               http_options: [plug: {Req.Test, __MODULE__}]
             )

    Req.Test.verify!(__MODULE__)
  end

  test "IPv6-only failure is explicit rather than a DNS fallback" do
    assert {:error, :unsupported_address_family} =
             Fetch.fetch("https://[2606:4700:4700::1111]/a", [])
  end
end
