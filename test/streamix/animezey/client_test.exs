defmodule Streamix.Animezey.ClientTest do
  use ExUnit.Case, async: false

  alias Streamix.Animezey.{Client, Session}

  defp request_options do
    [
      plug: {Req.Test, __MODULE__},
      quota_fun: fn _workload -> {:ok, :ok, 1} end,
      pacer_fun: fn _timeout -> :ok end
    ]
  end

  setup do
    previous = Application.get_env(:streamix, :animezey_provider)

    Application.put_env(:streamix, :animezey_provider,
      enabled: true,
      url: "https://animezey.download",
      session_cookie: "animezey_session=test-cookie",
      session_expires_at: System.system_time(:second) + 3_600
    )

    :ok =
      Session.put(%{
        cookie: "animezey_session=test-cookie",
        token: nil,
        expires_at: System.system_time(:second) + 3_600
      })

    on_exit(fn ->
      if previous do
        Application.put_env(:streamix, :animezey_provider, previous)
      else
        Application.delete_env(:streamix, :animezey_provider)
      end

      Session.headers()
    end)
  end

  test "lists a mediaCatalog page with the injected cookie" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/api/category/filmes"
      assert conn.query_string == "limit=100&offset=40&includeFacets=0"
      assert Plug.Conn.get_req_header(conn, "cookie") == ["animezey_session=test-cookie"]
      Req.Test.json(conn, %{"items" => [], "hasMore" => false})
    end)

    assert {:ok, %{"hasMore" => false}} =
             Client.list_category("filmes", request_options() ++ [offset: 40])
  end

  test "resolves a temporary download ticket with its real expiration" do
    expires_at = System.system_time(:second) + 900

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/api/d/ticket"
      assert conn.method == "POST"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert Jason.decode!(body) == %{"fileId" => "z1_file", "inline" => true}

      Req.Test.json(conn, %{
        "fileId" => "z1_file",
        "downloadUrl" => "https://cdn.example.test/signed-download",
        "expiresAt" => expires_at
      })
    end)

    assert {:ok, %{url: "https://cdn.example.test/signed-download", expires_at: expires}} =
             Client.download_ticket("z1_file", request_options())

    assert DateTime.to_unix(expires) == expires_at
  end

  test "expires the injected session on SESSION_REQUIRED and fails closed" do
    test_pid = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test_pid, :upstream_called)

      conn
      |> Plug.Conn.put_status(403)
      |> Req.Test.json(%{
        "error" => "Sessão inválida ou expirada",
        "code" => "SESSION_REQUIRED"
      })
    end)

    assert {:error, :session_required} = Client.get_media("tmdb:movie:1", request_options())
    assert_receive :upstream_called

    assert {:error, :session_required} = Client.get_media("tmdb:movie:1", request_options())
    refute_receive :upstream_called, 10
    assert %{configured: false} = Session.status()
  end

  test "verifies a manually supplied Turnstile token and stores the session cookie" do
    expires_at = System.system_time(:second) + 3_600

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/api/session/challenge" ->
          Req.Test.json(conn, %{
            "challenge" => "c2.challenge",
            "expiresAt" => expires_at,
            "turnstileSiteKey" => "site-key"
          })

        "/api/session/verify" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)

          assert Jason.decode!(body) == %{
                   "challenge" => "c2.challenge",
                   "turnstileToken" => "manual-turnstile-token"
                 }

          conn
          |> Plug.Conn.put_resp_header(
            "set-cookie",
            "animezey_session=renewed; Path=/; HttpOnly; Secure; SameSite=Lax"
          )
          |> Req.Test.json(%{"token" => "session-token", "expiresAt" => expires_at})
      end
    end)

    assert {:ok, %{expires_at: ^expires_at}} =
             Client.verify_turnstile("manual-turnstile-token", request_options())

    assert {:ok, headers, _credentials} = Session.headers()
    assert {"cookie", "animezey_session=renewed"} in headers
    assert {"x-session-token", "session-token"} in headers
  end
end
