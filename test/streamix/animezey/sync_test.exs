defmodule Streamix.Animezey.SyncTest do
  use Streamix.DataCase, async: false

  import Ecto.Query
  import Streamix.IptvFixtures

  alias Streamix.Animezey.{RequestBudget, Session, Sync}
  alias Streamix.{Catalog, Providers, Repo}
  alias Streamix.Iptv.{Episode, Movie, Series}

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

  describe "incremental runs" do
    setup do
      {:ok, requests} = Agent.start_link(fn -> [] end)
      %{requests: requests}
    end

    test "an unchanged listing costs no request per title", %{provider: provider} = context do
      stub(context)
      assert {:ok, %{unchanged_count: 0}} = sync(provider)
      assert length(media_requests(context)) == 2

      assert {:ok, stats} = sync(provider)
      assert %{unchanged_count: 2, movies_count: 0, series_count: 0} = stats
      assert media_requests(context) == []
      assert Repo.one!(Movie).dead_since == nil
      assert Repo.aggregate(from(e in Episode, where: is_nil(e.dead_since)), :count) == 2
    end

    test "reads again a title whose listing entry changed", %{provider: provider} = context do
      stub(context)
      assert {:ok, _stats} = sync(provider)
      media_requests(context)

      stub(context, %{"/api/category/series" => category("anilist:anime:20", %{"addedAt" => "x"})})

      assert {:ok, %{series_count: 1, unchanged_count: 1}} = sync(provider)
      assert media_requests(context) == ["/api/media/anilist%3Aanime%3A20"]
    end

    test "reads again a title whose file playback found missing",
         %{provider: provider} = context do
      stub(context)
      assert {:ok, _stats} = sync(provider)
      media_requests(context)

      Repo.update_all(Movie, set: [dead_since: DateTime.add(DateTime.utc_now(:second), 60)])
      assert {:ok, %{movies_count: 1}} = sync(provider)
      assert Repo.one!(Movie).dead_since == nil
    end

    test "lists the newest titles first", %{provider: provider} do
      test_pid = self()

      Req.Test.stub(__MODULE__, fn conn ->
        if conn.request_path == "/api/category/filmes",
          do: send(test_pid, {:params, Plug.Conn.fetch_query_params(conn).query_params})

        api_response(conn)
      end)

      assert {:ok, _stats} = sync(provider)
      assert_received {:params, %{"sort" => "recent", "limit" => "100"}}

      # A cursor saved before the order was chosen keeps the order it started in.
      cursor = %{"category" => "filmes", "offset" => 0}
      assert {:ok, _stats} = Sync.sync_provider(provider, request_options() ++ [cursor: cursor])
      assert_received {:params, params}
      refute Map.has_key?(params, "sort")
    end

    test "one unreadable title does not stop the rest", %{provider: provider} = context do
      stub(context, %{"/api/media/tmdb%3Amovie%3A347201" => 500})
      assert {:ok, %{failed_count: 1, series_count: 1}} = sync(provider)

      stub(context)
      assert {:ok, %{movies_count: 1, unchanged_count: 1}} = sync(provider)
    end

    test "keeps the cursor when the listing is unavailable", %{provider: provider} = context do
      stub(context, %{"/api/category/series" => 502})

      assert {:pause, %{"category" => "series", "offset" => 0},
              {:upstream_unavailable, {:http_error, 502}}} = sync(provider)
    end

    test "hides an episode the title no longer lists", %{provider: provider} = context do
      stub(context)
      assert {:ok, _stats} = sync(provider)

      detail = Map.update!(series_detail(), "files", &Enum.take(&1, 1))
      changed = category("anilist:anime:20", %{"availableFilesCount" => 1})
      media = "/api/media/anilist%3Aanime%3A20"

      unread = Map.put(detail, "versions", [%{"id" => "v", "needsSync" => true, "files" => []}])
      stub(context, %{"/api/category/series" => changed, media => unread})
      assert {:ok, _stats} = sync(provider)
      assert Repo.aggregate(from(e in Episode, where: not is_nil(e.dead_since)), :count) == 0

      stub(context, %{"/api/category/series" => changed, media => detail})
      assert {:ok, _stats} = sync(provider)

      assert [2] =
               Repo.all(
                 from(e in Episode, where: not is_nil(e.dead_since), select: e.episode_num)
               )
    end

    test "stores a series listed among the movies as a series", %{provider: provider} = context do
      detail = put_in(series_detail(), ["media", "mediaType"], "anime")
      item = %{"media" => %{"mediaKey" => "anilist:anime:20", "mediaType" => "anime"}}

      stub(context, %{
        "/api/category/filmes" => %{"items" => [item], "hasMore" => false},
        "/api/media/anilist%3Aanime%3A20" => detail
      })

      assert {:ok, %{movies_count: 0}} = sync(provider)
      assert Repo.aggregate(Movie, :count) == 0
      assert Repo.aggregate(Series, :count) == 1
    end
  end

  test "keeps files hidden for as long as they stay unlisted", %{provider: provider} do
    hidden_at = DateTime.add(DateTime.utc_now(:second), -6, :day)

    gone = movie_fixture(provider, %{stream_id: 5, gindex_path: "z1_gone"})
    Repo.update_all(Movie, set: [dead_since: hidden_at])

    Req.Test.stub(__MODULE__, &api_response/1)
    assert {:ok, _stats} = sync(provider)
    assert DateTime.diff(DateTime.utc_now(), Repo.reload!(gone).dead_since) < 60
  end

  test "hides nothing when a category comes back much smaller", %{provider: provider} do
    old = DateTime.add(DateTime.utc_now(:second), -10, :day)
    stale = movie_fixture(provider, %{stream_id: 5, gindex_path: "z1_stale"})
    Repo.update_all(Movie, set: [updated_at: old])

    for id <- 1..30 do
      Catalog.record_animezey_item(
        provider.id,
        %{
          category: "filmes",
          media_key: "tmdb:movie:#{id}",
          kind: "movie",
          external_id: id,
          fingerprint: "f"
        },
        old
      )
    end

    Req.Test.stub(__MODULE__, &api_response/1)
    assert {:ok, _stats} = sync(provider)
    assert Repo.reload!(stale).dead_since == nil
  end

  defp sync(provider), do: Sync.sync_provider(provider, request_options())

  defp stub(%{requests: requests}, overrides \\ %{}) do
    Req.Test.stub(__MODULE__, fn conn ->
      Agent.update(requests, &[conn.request_path | &1])

      case overrides[conn.request_path] do
        nil -> api_response(conn)
        status when is_integer(status) -> Plug.Conn.send_resp(conn, status, "")
        body -> Req.Test.json(conn, body)
      end
    end)
  end

  defp media_requests(%{requests: requests}) do
    requests
    |> Agent.get_and_update(&{&1, []})
    |> Enum.filter(&String.starts_with?(&1, "/api/media/"))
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

  defp category(media_key, item \\ %{}) do
    item = Map.put(item, "media", %{"mediaKey" => media_key})
    %{"items" => [item], "hasMore" => false}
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
