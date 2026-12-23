defmodule Streamix.Animezey.UrlCacheTest do
  use Streamix.DataCase, async: false

  import Streamix.IptvFixtures

  alias Streamix.Animezey
  alias Streamix.Animezey.Session
  alias Streamix.Iptv.{Episode, Season}
  alias Streamix.{Providers, Repo}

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

  describe "a file Animezey no longer has" do
    setup %{provider: provider} do
      series = series_content_fixture(provider, %{tmdb_id: "225171"})

      season =
        %Season{}
        |> Season.changeset(%{season_number: 1, series_id: series.id})
        |> Repo.insert!()

      episodes =
        for number <- [8, 9] do
          %Episode{}
          |> Episode.changeset(%{
            episode_id: number,
            episode_num: number,
            season_id: season.id,
            catalog_item_id: catalog_item_fixture("episode", provider.id).id,
            gindex_path: "/1:/Show/E0#{number}.mkv"
          })
          |> Repo.insert!()
        end

      %{episodes: episodes}
    end

    test "is found again under its new id, with the rest of the series", %{episodes: episodes} do
      stub_catalog(%{"/api/media/tmdb%3Atv%3A225171" => series_detail([8, 9])})
      [eighth, ninth] = episodes

      assert {:ok, "https://cdn.example.test/z1_e9"} = Animezey.get_episode_url(ninth.id)
      assert Repo.reload!(ninth).gindex_path == "z1_e9"
      assert Repo.reload!(eighth).gindex_path == "z1_e8"
    end

    test "is hidden and not asked for again when the title has no copy of it", %{
      episodes: [_eighth, ninth]
    } do
      stub_catalog(%{"/api/media/tmdb%3Atv%3A225171" => series_detail([8])})

      assert {:error, {:http_error, 404}} = Animezey.get_episode_url(ninth.id)
      await_marks()
      assert Repo.reload!(ninth).dead_since
      assert_received {:request, "/api/media/tmdb%3Atv%3A225171"}
      flush_requests()

      assert {:error, {:http_error, 404}} = Animezey.get_episode_url(ninth.id)
      refute_received {:request, _path}
    end

    test "plays a duplicate movie row from the file of its title", %{provider: provider} do
      movie_fixture(provider, %{stream_id: 77, tmdb_id: "77", gindex_path: "z1_new"})
      copy = movie_fixture(provider, %{stream_id: 5, tmdb_id: "77", gindex_path: "/1:/old.mkv"})

      stub_catalog(%{
        "/api/media/tmdb%3Amovie%3A77" => %{
          "media" => %{"mediaKey" => "tmdb:movie:77", "provider" => "tmdb", "externalId" => "77"},
          "files" => [%{"id" => "z1_new", "name" => "new.mkv", "isFolder" => false}]
        }
      })

      assert {:ok, "https://cdn.example.test/z1_new"} = Animezey.get_movie_url(copy.id)
    end
  end

  # Tickets exist only for current ids; anything else answers as Animezey does.
  defp stub_catalog(media) do
    test_pid = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test_pid, {:request, conn.request_path})
      conn = Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:json], json_decoder: Jason))

      case {conn.request_path, conn.body_params} do
        {"/api/d/ticket", %{"fileId" => "z1_" <> _rest = id}} ->
          Req.Test.json(conn, %{
            "downloadUrl" => "https://cdn.example.test/" <> id,
            "expiresAt" => System.system_time(:second) + 900
          })

        {path, _params} when is_map_key(media, path) ->
          Req.Test.json(conn, media[path])

        _other ->
          conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
      end
    end)

    Req.Test.allow(__MODULE__, self(), Process.whereis(Streamix.Animezey.UrlCache))
  end

  defp series_detail(numbers) do
    %{
      "media" => %{"mediaKey" => "tmdb:tv:225171", "provider" => "tmdb", "externalId" => "225171"},
      "files" =>
        for number <- numbers do
          %{
            "id" => "z1_e#{number}",
            "name" => "E#{number}.mkv",
            "isFolder" => false,
            "seasonNum" => 1,
            "episodeNum" => number
          }
        end
    }
  end

  # The availability mark is written by a background task.
  defp await_marks do
    for pid <- Task.Supervisor.children(Streamix.TaskSupervisor) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5_000
    end
  end

  defp flush_requests do
    receive do
      {:request, _path} -> flush_requests()
    after
      0 -> :ok
    end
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
