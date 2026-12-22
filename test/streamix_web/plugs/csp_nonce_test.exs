defmodule StreamixWeb.Plugs.CSPNonceTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias StreamixWeb.Plugs.CSPNonce

  test "frame-src allows only the approved public embed hosts" do
    conn =
      :get
      |> conn("/watch/movie/1")
      |> CSPNonce.call([])
      |> send_resp(200, "ok")

    assert [csp] = get_resp_header(conn, "content-security-policy")

    assert csp =~
             "frame-src 'self' https://bingeapi.st https://www.viduki.net"

    refute csp =~ "frame-src 'self' https:;"
    refute csp =~ "https://attacker.example"
  end
end
