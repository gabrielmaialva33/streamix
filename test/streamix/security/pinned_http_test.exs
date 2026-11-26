defmodule Streamix.Security.PinnedHttpTest do
  use ExUnit.Case, async: true

  alias Streamix.Security.{PinnedHttp, UrlValidator}

  test "authorization retains the approved IPv4 address and rejects ambiguous DNS" do
    resolver = fn
      _, :inet, _ -> {:ok, [{93, 184, 216, 34}]}
      _, :inet6, _ -> {:ok, []}
    end

    assert {:ok, target} =
             UrlValidator.authorize_url("https://fixture.invalid/a", resolver: resolver)

    assert target.ip == {93, 184, 216, 34}
    assert target.host == "fixture.invalid"
    assert target.policy == :public

    mixed = fn
      _, :inet, _ -> {:ok, [{93, 184, 216, 34}, {127, 0, 0, 1}]}
      _, :inet6, _ -> {:ok, []}
    end

    assert {:error, :unsafe_url} =
             UrlValidator.authorize_url("https://fixture.invalid/a", resolver: mixed)

    timeout = fn
      _, :inet, _ -> {:ok, [{93, 184, 216, 34}]}
      _, :inet6, _ -> {:error, :timeout}
    end

    assert {:error, :unsafe_url} =
             UrlValidator.authorize_url("https://fixture.invalid/a", resolver: timeout)
  end

  test "mapped addresses and unsupported IPv6 cannot fall back to DNS" do
    assert {:error, :unsafe_url} = UrlValidator.authorize_url("http://[::ffff:127.0.0.1]/")
    assert {:error, :unsafe_url} = UrlValidator.authorize_url("http://127.1/")

    assert {:error, :unsupported_address_family} =
             UrlValidator.authorize_url("https://[2606:4700:4700::1111]/")
  end

  test "private redirects are returned untouched and each next hop must be authorized" do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "http://127.0.0.1/private")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert {:ok, %{status: 302}} =
             PinnedHttp.request(url: "https://93.184.216.34/a", plug: {Req.Test, __MODULE__})

    assert {:error, :unsafe_url} =
             PinnedHttp.request(url: "http://127.0.0.1/private", plug: {Req.Test, __MODULE__})
  end

  test "one DNS result connects to a numeric peer while callbacks and Host retain the original URL" do
    parent = self()
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, {_, port}} = :inet.sockname(listener)
    on_exit(fn -> :gen_tcp.close(listener) end)

    server =
      Task.async(fn ->
        {:ok, socket} = :gen_tcp.accept(listener, 5000)
        {:ok, headers} = :gen_tcp.recv(socket, 0, 5000)
        send(parent, {:headers, headers})

        :gen_tcp.send(
          socket,
          "HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\n12345678"
        )

        :gen_tcp.close(socket)
      end)

    resolver = fn _, family, _ ->
      send(parent, {:resolve, family})
      if family == :inet, do: {:ok, [{127, 0, 0, 1}]}, else: {:ok, []}
    end

    url = "http://fixture.invalid:#{port}/token?once=1"

    into = fn {:data, _}, {request, response} ->
      assert URI.to_string(request.url) == url
      {:halt, {request, Req.Response.put_private(response, :limited, true)}}
    end

    assert {:ok, response} =
             PinnedHttp.request([url: url, into: into],
               resolver: resolver,
               allow_private_network: true
             )

    assert response.private[:limited]
    assert_receive {:resolve, :inet}
    assert_receive {:resolve, :inet6}
    refute_received {:resolve, _}
    assert_receive {:headers, headers}
    assert String.downcase(headers) =~ "host: fixture.invalid:#{port}"
    Task.await(server)
  end
end
