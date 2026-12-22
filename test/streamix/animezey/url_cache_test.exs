defmodule Streamix.Animezey.UrlCacheTest do
  use Streamix.DataCase, async: false

  import Streamix.IptvFixtures

  alias Streamix.Animezey
  alias Streamix.Animezey.Session
  alias Streamix.Providers

  setup do
    previous = Application.get_env(:streamix, :animezey_provider)
    previous_request_options = Application.get_env(:streamix, :animezey_request_options)

    Application.put_env(:streamix, :animezey_request_options,
      plug: {Req.Test, __MODULE__},
      quota_fun: fn _workload -> {:ok, :ok, 1} end,
      pacer_fun: fn _timeout -> :ok end
    )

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

    provider =
      global_provider_fixture(%{
        provider_type: :animezey,
        url: "https://animezey.download",
        gindex_url: "https://animezey.download"
      })

    movie = movie_fixture(provider, %{gindex_path: "z1_movie"})
    :ok = Animezey.clear_url_cache()

    on_exit(fn ->
      if previous do
        Application.put_env(:streamix, :animezey_provider, previous)
      else
        Application.delete_env(:streamix, :animezey_provider)
      end

      if previous_request_options do
        Application.put_env(:streamix, :animezey_request_options, previous_request_options)
      else
        Application.delete_env(:streamix, :animezey_request_options)
      end

      Animezey.clear_url_cache()
    end)

    %{movie: movie, provider: provider}
  end

  test "reuses a ticket only while expiresAt leaves a refresh margin", %{movie: movie} do
    expires_at = System.system_time(:second) + 900

    test_pid = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test_pid, :ticket_requested)

      Req.Test.json(conn, %{
        "fileId" => "z1_movie",
        "downloadUrl" => "https://cdn.example.test/ticket",
        "expiresAt" => expires_at
      })
    end)

    Req.Test.allow(__MODULE__, self(), Process.whereis(Streamix.Animezey.UrlCache))

    assert {:ok, "https://cdn.example.test/ticket"} = Animezey.get_movie_url(movie.id)
    assert_receive :ticket_requested

    assert {:ok, "https://cdn.example.test/ticket"} = Animezey.get_movie_url(movie.id)
    refute_receive :ticket_requested, 10
  end

  test "marks the provider degraded when its session expires", %{movie: movie, provider: provider} do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(403)
      |> Req.Test.json(%{
        "error" => "Sessão inválida ou expirada",
        "code" => "SESSION_REQUIRED"
      })
    end)

    Req.Test.allow(__MODULE__, self(), Process.whereis(Streamix.Animezey.UrlCache))

    assert {:error, :session_required} = Animezey.get_movie_url(movie.id)

    provider = Providers.get_provider!(provider.id)
    assert provider.health_status == :degraded
    assert provider.degraded_reason == "session_required"
  end
end
