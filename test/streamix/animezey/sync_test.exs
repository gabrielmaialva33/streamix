defmodule Streamix.Animezey.SyncTest do
  use Streamix.DataCase, async: false

  import Streamix.IptvFixtures

  alias Streamix.Animezey.{RequestBudget, Session, Sync}
  alias Streamix.Iptv.{Episode, Movie, Series}
  alias Streamix.{Providers, Repo}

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

    provider =
      global_provider_fixture(%{
        provider_type: :animezey,
        url: "https://animezey.download",
        gindex_url: "https://animezey.download"
      })

    on_exit(fn ->
      if previous do
        Application.put_env(:streamix, :animezey_provider, previous)
      else
        Application.delete_env(:streamix, :animezey_provider)
      end
    end)

    %{provider: provider}
  end

  test "syncs pre-matched movies and episodes and refreshes provider counts", %{
    provider: provider
  } do
    Req.Test.stub(__MODULE__, &api_response/1)

    assert {:ok, stats} = Sync.sync_provider(provider, request_options())
    assert stats.movies_count == 1
    assert stats.series_count == 1
    assert stats.episodes_count == 2

    movie = Repo.one!(Movie)
    assert movie.tmdb_id == "347201"
    assert movie.name == "Boruto"
    assert movie.gindex_path == "z1_movie"

    series = Repo.one!(Series)
    assert series.name == "Naruto"
    assert series.anilist_id == 20
    assert Repo.aggregate(Episode, :count) == 2

    provider = Providers.get_provider!(provider.id)
    assert provider.sync_status == "completed"
    assert provider.movies_count == 1
    assert provider.series_count == 1
  end

  test "reuses canonical legacy identities and quarantines stale files", %{provider: provider} do
    canonical =
      movie_fixture(provider, %{
        stream_id: 999,
        tmdb_id: "347201",
        gindex_path: "/legacy/canonical.mkv",
        dead_since: ~U[2020-01-01 00:00:00Z]
      })

    stale =
      movie_fixture(provider, %{
        stream_id: 1_000,
        name: "Legacy only",
        gindex_path: "/legacy/stale.mkv"
      })

    series =
      series_content_fixture(provider, %{
        series_id: 999,
        anilist_id: 20,
        gindex_path: "/legacy/series"
      })

    old_timestamp = ~U[2020-01-01 00:00:00Z]

    Repo.update_all(Movie, set: [updated_at: old_timestamp])
    Repo.update_all(Series, set: [updated_at: old_timestamp])
    Req.Test.stub(__MODULE__, &api_response/1)

    cursor = %{"category" => "filmes", "offset" => 0, "started_at" => "2026-01-01T00:00:00Z"}

    assert {:ok, _stats} = Sync.sync_provider(provider, request_options() ++ [cursor: cursor])

    canonical = Repo.reload!(canonical)
    assert canonical.id
    assert canonical.stream_id == 347_201
    assert canonical.gindex_path == "z1_movie"
    assert canonical.dead_since == nil

    assert Repo.reload!(stale).dead_since != nil

    series = Repo.reload!(series)
    assert series.id
    assert series.series_id == -20
    assert series.gindex_path == "anilist:anime:20"
  end

  test "returns the current page cursor when the request slice is exhausted", %{
    provider: provider
  } do
    Req.Test.stub(__MODULE__, &api_response/1)

    assert {:pause, %{"category" => "filmes", "offset" => 0}, {:slice_exhausted, 1}} =
             RequestBudget.run(1, fn -> Sync.sync_provider(provider, request_options()) end)

    assert Repo.aggregate(Movie, :count) == 0
  end

  defp api_response(conn) do
    case conn.request_path do
      "/api/category/filmes" ->
        Req.Test.json(conn, category("tmdb:movie:347201"))

      "/api/category/series" ->
        Req.Test.json(conn, category("anilist:anime:20"))

      "/api/category/" <> _empty_category ->
        Req.Test.json(conn, %{"items" => [], "hasMore" => false})

      "/api/media/tmdb%3Amovie%3A347201" ->
        Req.Test.json(conn, movie_detail())

      "/api/media/anilist%3Aanime%3A20" ->
        Req.Test.json(conn, series_detail())
    end
  end

  defp category(media_key) do
    %{"items" => [%{"media" => %{"mediaKey" => media_key}}], "hasMore" => false}
  end

  defp movie_detail do
    %{
      "media" => %{
        "mediaKey" => "tmdb:movie:347201",
        "provider" => "tmdb",
        "externalId" => "347201",
        "titlePt" => "Boruto"
      },
      "files" => [
        %{"id" => "z1_movie", "name" => "Boruto.mkv", "isFolder" => false}
      ],
      "versions" => []
    }
  end

  defp series_detail do
    %{
      "media" => %{
        "mediaKey" => "anilist:anime:20",
        "provider" => "anilist",
        "externalId" => "20",
        "anilistId" => 20,
        "titlePt" => "Naruto"
      },
      "files" => [
        %{
          "id" => "z1_ep1",
          "name" => "Naruto 01.mp4",
          "isFolder" => false,
          "seasonNum" => 1,
          "episodeNum" => 1
        },
        %{
          "id" => "z1_ep2",
          "name" => "Naruto 02.mp4",
          "isFolder" => false,
          "seasonNum" => 1,
          "episodeNum" => 2
        }
      ],
      "versions" => []
    }
  end
end
