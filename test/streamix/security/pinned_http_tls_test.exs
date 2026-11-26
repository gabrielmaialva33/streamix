defmodule Streamix.Security.PinnedHttpTLSTest do
  use ExUnit.Case, async: false
  alias Streamix.Security.{HttpPoolManager, PinnedHttp}

  test "explicit numeric connection preserves hostname verification and Host via a supervised tagged pool" do
    cert = Path.expand("test/fixtures/pinned_http/ca.pem")
    key = Path.expand("test/fixtures/pinned_http/server-key.pem")
    server_cert = Path.expand("test/fixtures/pinned_http/server.pem")

    {:ok, listener} =
      :ssl.listen(0,
        active: false,
        mode: :binary,
        ip: {127, 0, 0, 1},
        certfile: String.to_charlist(server_cert),
        keyfile: String.to_charlist(key),
        reuseaddr: true
      )

    {:ok, {_, port}} = :ssl.sockname(listener)
    on_exit(fn -> :ssl.close(listener) end)
    parent = self()

    server =
      Task.async(fn ->
        {:ok, socket} = :ssl.transport_accept(listener, 5000)
        {:ok, socket} = :ssl.handshake(socket, 5000)
        {:ok, headers} = :ssl.recv(socket, 0, 5000)
        {:ok, information} = :ssl.connection_information(socket, [:sni_hostname])
        send(parent, {:observed, headers, information})

        :ssl.send(
          socket,
          "HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\n12345678"
        )

        :ssl.close(socket)
      end)

    start_supervised!({Finch, name: __MODULE__.Finch})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: __MODULE__.Pools})

    manager =
      start_supervised!(
        {HttpPoolManager,
         name: __MODULE__.Manager,
         finch: __MODULE__.Finch,
         supervisor: __MODULE__.Pools,
         transport_opts: [cacertfile: cert]}
      )

    url = "https://fixture.invalid:#{port}/fixture"

    resolver = fn
      _, :inet, _ -> {:ok, [{127, 0, 0, 1}]}
      _, :inet6, _ -> {:ok, []}
    end

    into = fn {:data, body}, {request, response} ->
      send(parent, {:bounded, byte_size(body)})
      {:halt, {request, Req.Response.put_private(response, :too_large, true)}}
    end

    assert {:ok, response} =
             PinnedHttp.request([url: url, decode_body: false, into: into],
               resolver: resolver,
               allow_private_network: true,
               pool_manager: manager
             )

    assert response.private[:too_large]
    assert_receive {:bounded, 8}
    assert_receive {:observed, headers, information}
    assert String.downcase(headers) =~ "host: fixture.invalid:#{port}"
    assert to_string(information[:sni_hostname]) == "fixture.invalid"
    Task.await(server)
  end

  test "wrong certificate hostname is rejected by the same pool adapter" do
    cert = Path.expand("test/fixtures/pinned_http/ca.pem")
    key = Path.expand("test/fixtures/pinned_http/server-key.pem")
    server_cert = Path.expand("test/fixtures/pinned_http/server.pem")

    {:ok, listener} =
      :ssl.listen(0,
        active: false,
        mode: :binary,
        ip: {127, 0, 0, 1},
        certfile: String.to_charlist(server_cert),
        keyfile: String.to_charlist(key),
        reuseaddr: true
      )

    {:ok, {_, port}} = :ssl.sockname(listener)
    on_exit(fn -> :ssl.close(listener) end)
    parent = self()

    server =
      Task.async(fn ->
        {:ok, socket} = :ssl.transport_accept(listener, 5000)
        result = :ssl.handshake(socket, 5000)
        send(parent, {:handshake_result, result})
      end)

    start_supervised!({Finch, name: __MODULE__.Finch})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: __MODULE__.Pools})

    manager =
      start_supervised!(
        {HttpPoolManager,
         name: __MODULE__.Manager,
         finch: __MODULE__.Finch,
         supervisor: __MODULE__.Pools,
         transport_opts: [cacertfile: cert]}
      )

    url = "https://wrong.invalid:#{port}/fixture"

    resolver = fn
      _, :inet, _ -> {:ok, [{127, 0, 0, 1}]}
      _, :inet6, _ -> {:ok, []}
    end

    into = fn {:data, body}, {request, response} ->
      send(parent, {:bounded, byte_size(body)})
      {:halt, {request, Req.Response.put_private(response, :too_large, true)}}
    end

    assert {:error, %Req.TransportError{reason: {:tls_alert, {:bad_certificate, _}}}} =
             PinnedHttp.request([url: url, decode_body: false, into: into],
               resolver: resolver,
               allow_private_network: true,
               pool_manager: manager
             )

    assert_receive {:handshake_result, {:error, _}}
    refute_received {:bounded, _}
    Task.await(server)
  end
end
