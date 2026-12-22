defmodule StreamixWeb.PlayerLiveTest do
  use StreamixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Streamix.IptvFixtures

  alias Streamix.{AccountsFixtures, Billing, Library}
  alias Streamix.Billing.Plan
  alias Streamix.Billing.Subscription
  alias Streamix.Iptv.{Episode, Season}
  alias Streamix.Programming.Station
  alias Streamix.Repo
  alias Streamix.Torrent.TorrentStream
  alias StreamixWeb.PlayerHelpers

  defp plan_fixture(attrs \\ %{}) do
    params =
      Enum.into(attrs, %{
        name: "Premium",
        slug: "premium-#{System.unique_integer([:positive])}",
        description: "Acesso global ao catálogo e recursos premium.",
        price_cents: 1_999,
        currency: "BRL",
        billing_interval: "month",
        active: true,
        grants_global_access: true
      })

    %Plan{}
    |> Plan.changeset(params)
    |> Repo.insert!()
  end

  defp subscription_fixture(user, plan, attrs \\ %{}) do
    params =
      Enum.into(attrs, %{
        status: "active",
        starts_at: DateTime.utc_now(),
        expires_at: nil,
        canceled_at: nil,
        source: "stripe",
        external_reference: "sub_test_#{System.unique_integer([:positive])}"
      })

    %Subscription{}
    |> Subscription.create_changeset(user, plan, params)
    |> Repo.insert!()
  end

  defp global_gindex_provider_fixture(user, attrs \\ %{}) do
    provider_fixture(
      user,
      Enum.into(attrs, %{
        visibility: "global",
        is_system: true,
        provider_type: :animezey,
        is_active: true,
        url: "http://127.0.0.1:65535",
        gindex_url: "http://127.0.0.1:65535"
      })
    )
  end

  describe "mount access control" do
    setup :register_and_log_in_user

    test "rejects malformed ids before querying Ecto" do
      assert {:error, :not_found} = PlayerHelpers.load_content_preflight("movie", "nope", 1)
      assert {:error, :not_found} = PlayerHelpers.load_content_preflight("episode", "nope", 1)

      assert {:error, :not_found} =
               PlayerHelpers.load_content_preflight("live_channel", "nope", 1)

      assert {:error, :not_found} = PlayerHelpers.load_content_preflight("gindex", "nope", 1)

      assert {:error, :not_found} =
               PlayerHelpers.load_content_preflight("gindex_episode", "nope", 1)
    end

    test "torrent preflight carries the movie IMDb id into player content", %{user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          is_system: false,
          provider_type: "torrent",
          is_active: true
        })

      movie = movie_fixture(provider, %{name: "Torrent Legendado", imdb_id: "tt15047880"})
      info_hash = :crypto.strong_rand_bytes(20) |> Base.encode16(case: :lower)

      stream =
        %TorrentStream{}
        |> TorrentStream.changeset(%{
          info_hash: info_hash,
          magnet_uri: "magnet:?xt=urn:btih:#{info_hash}",
          source_slug: "test",
          movie_id: movie.id
        })
        |> Repo.insert!()

      assert {:ok, content, loaded_provider} =
               PlayerHelpers.load_content_preflight("torrent", stream.id, user.id)

      assert content.imdb_id == "tt15047880"
      assert loaded_provider.id == provider.id
    end

    test "generic movie route opens torrent content through the swarm gate", %{
      conn: conn,
      user: user
    } do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          is_system: false,
          provider_type: "torrent",
          is_active: true
        })

      movie =
        movie_fixture(provider, %{
          name: "Torrent pela rota genérica",
          title: "Torrent pela rota genérica"
        })

      info_hash = :crypto.strong_rand_bytes(20) |> Base.encode16(case: :lower)

      _stream =
        %TorrentStream{}
        |> TorrentStream.changeset(%{
          info_hash: info_hash,
          magnet_uri: "magnet:?xt=urn:btih:#{info_hash}",
          source_slug: "test",
          movie_id: movie.id,
          seeders: 42
        })
        |> Repo.insert!()

      html =
        conn
        |> get(~p"/watch/movie/#{movie.id}")
        |> html_response(200)

      assert html =~ ~s(id="torrent-swarm-close-btn")
      assert html =~ "Torrent pela rota genérica"
    end

    test "customer without subscription is redirected to /plans when opening global content", %{
      conn: conn,
      user: user
    } do
      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      channel = channel_fixture(provider, %{name: "Canal Global Bloqueado"})

      result = live(conn, ~p"/watch/live_channel/#{channel.id}")

      assert {:error, {:redirect, %{to: to, flash: flash}}} = result
      assert to =~ "/plans?return_to="
      assert to =~ URI.encode_www_form(~p"/watch/live_channel/#{channel.id}")
      assert flash["error"] =~ "assinatura"

      {:ok, plans_conn} = follow_redirect(result, conn, to)
      refute html_response(plans_conn, 200) =~ "Canal Global Bloqueado"
    end

    test "customer without subscription is redirected to /plans when opening global movie content",
         %{
           conn: conn,
           user: user
         } do
      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      movie = movie_fixture(provider, %{title: "Filme Global Bloqueado", name: "Filme Global"})

      result = live(conn, ~p"/watch/movie/#{movie.id}")

      assert {:error, {:redirect, %{to: to, flash: flash}}} = result
      assert to =~ "/plans?return_to="
      assert to =~ URI.encode_www_form(~p"/watch/movie/#{movie.id}")
      assert flash["error"] =~ "assinatura"
    end

    test "customer without subscription is redirected to /plans before resolving gindex content",
         %{
           conn: conn,
           user: user
         } do
      provider = global_gindex_provider_fixture(user)

      movie =
        movie_fixture(provider, %{name: "GIndex Bloqueado", gindex_path: "/1:/Filmes/demo.mp4"})

      result = live(conn, ~p"/watch/gindex/#{movie.id}")

      assert {:error, {:redirect, %{to: to, flash: flash}}} = result
      assert to =~ "/plans?return_to="
      assert to =~ URI.encode_www_form(~p"/watch/gindex/#{movie.id}")
      assert flash["error"] =~ "assinatura"
    end

    test "customer with active subscription can open global content", %{conn: conn, user: user} do
      plan = plan_fixture()
      _subscription = subscription_fixture(user, plan)

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      channel = channel_fixture(provider, %{name: "Canal Global Permitido"})

      {:ok, _view, html} = live(conn, ~p"/watch/live_channel/#{channel.id}")

      assert html =~ "Canal Global Permitido"
    end

    test "a reconnecting tab supersedes its own playback session instead of hitting the screen limit",
         %{conn: conn, user: user} do
      plan = plan_fixture()
      Billing.sync_plan_features!(plan, %{concurrent_streams: 1})
      _subscription = subscription_fixture(user, plan)

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      channel = channel_fixture(provider, %{name: "Canal Reconectado"})
      tab_a = put_connect_params(conn, %{"_client_id" => "tab-a"})

      {:ok, _first, html} = live(tab_a, ~p"/watch/live_channel/#{channel.id}")
      assert html =~ "Canal Reconectado"

      {:ok, _second, html} = live(tab_a, ~p"/watch/live_channel/#{channel.id}")
      assert html =~ "Canal Reconectado"
      assert Billing.active_playback_count(user) == 1

      tab_b = put_connect_params(conn, %{"_client_id" => "tab-b"})

      assert {:error, {:redirect, %{to: "/plans?upgrade=screens"}}} =
               live(tab_b, ~p"/watch/live_channel/#{channel.id}")
    end

    test "request_token_refresh re-signs the stream and pushes the new URLs", %{
      conn: conn,
      user: user
    } do
      plan = plan_fixture()
      _subscription = subscription_fixture(user, plan)

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      channel = channel_fixture(provider, %{name: "Canal Token"})

      {:ok, view, _html} = live(conn, ~p"/watch/live_channel/#{channel.id}")

      render_hook(view, "request_token_refresh", %{})

      assert_push_event(view, "refresh_token", %{url: url, proxyUrl: proxy_url})
      assert url =~ "/api/stream/proxy?token="
      assert proxy_url == url

      # A second request inside the throttle window is ignored.
      render_hook(view, "request_token_refresh", %{})
      refute_push_event(view, "refresh_token", %{})
    end

    # The attack path for the telemetry-handler detach: `player_error` carries
    # browser-supplied values, and a non-string `stage` raises where a handler
    # interpolates it. `:telemetry` answers a raising handler by detaching it,
    # which is how one websocket frame silenced the authentication audit trail.
    test "a hostile player_error cannot detach the telemetry handlers", %{
      conn: conn,
      user: user
    } do
      plan = plan_fixture()
      _subscription = subscription_fixture(user, plan)

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      channel = channel_fixture(provider, %{name: "Canal Telemetria"})
      {:ok, view, _html} = live(conn, ~p"/watch/live_channel/#{channel.id}")

      ref = make_ref()
      parent = self()

      :telemetry.attach(
        {__MODULE__, ref},
        [:streamix, :player, :error],
        fn _event, _measurements, meta, _ -> send(parent, {ref, meta}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach({__MODULE__, ref}) end)

      render_hook(view, "player_error", %{
        "stage" => %{"nested" => "map"},
        "engine" => %{"also" => "a map"}
      })

      assert_receive {^ref, meta}

      assert is_binary(meta.stage),
             "browser-supplied stage reached telemetry metadata unnormalized"

      assert is_binary(meta.engine) or is_nil(meta.engine),
             "browser-supplied engine reached telemetry metadata unnormalized"
    end

    # `trackWatchTime()` computes `Date.now() - this.startTime`, and
    # `this.startTime` is never assigned anywhere in assets/js — so the value is
    # NaN, which `JSON.stringify` turns into null on the way to the server.
    # This pins what the server does with that.
    test "update_watch_time survives the null duration the client actually sends", %{
      conn: conn,
      user: user
    } do
      plan = plan_fixture()
      _subscription = subscription_fixture(user, plan)

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      movie = movie_fixture(provider, %{name: "Filme Watch Time"})
      {:ok, view, _html} = live(conn, ~p"/watch/movie/#{movie.id}")

      render_hook(view, "update_watch_time", %{"duration" => nil})

      # Surviving means still answering. A dead view raises here instead.
      assert is_binary(render(view)),
             "a null duration from the player killed the LiveView"

      # And it must still do real work afterwards, not merely be alive.
      render_hook(view, "progress_update", %{"current_time" => 12, "duration" => 3600})
      assert is_binary(render(view))
    end

    test "request_token_refresh sends a lapsed subscriber to /plans", %{conn: conn, user: user} do
      plan = plan_fixture()
      subscription = subscription_fixture(user, plan)

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      channel = channel_fixture(provider, %{name: "Canal Expirado"})

      {:ok, view, _html} = live(conn, ~p"/watch/live_channel/#{channel.id}")

      subscription
      |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(:second), -60, :second))
      |> Repo.update!()

      render_hook(view, "request_token_refresh", %{})

      expected_redirect = ~p"/plans?return_to=#{~p"/watch/live_channel/#{channel.id}"}"
      assert_redirect(view, expected_redirect)
    end

    test "private and public content owned by the user still opens without subscription", %{
      conn: conn,
      user: user
    } do
      for visibility <- ["private", "public"] do
        provider =
          provider_fixture(user, %{
            visibility: visibility,
            is_system: false,
            provider_type: "xtream",
            is_active: true
          })

        channel = channel_fixture(provider, %{name: "#{String.capitalize(visibility)} Canal"})

        {:ok, _view, html} = live(conn, ~p"/watch/live_channel/#{channel.id}")

        assert html =~ "#{String.capitalize(visibility)} Canal"
      end
    end

    test "moves terminal VOD playback to the next equivalent healthy source", %{
      conn: conn,
      user: user
    } do
      provider_a =
        provider_fixture(user, %{
          name: "Fonte A",
          visibility: "private",
          provider_type: "xtream",
          is_active: true
        })

      provider_b =
        provider_fixture(user, %{
          name: "Fonte B",
          visibility: "private",
          provider_type: "xtream",
          is_active: true
        })

      movie_a =
        movie_fixture(provider_a, %{
          name: "Filme com redundância",
          title: "Filme com redundância",
          year: 2025,
          tmdb_id: "991122",
          stream_id: 81_001
        })

      movie_b =
        movie_fixture(provider_b, %{
          name: "Filme com redundância 1080p",
          title: "Filme com redundância 1080p",
          year: 2025,
          tmdb_id: "991122",
          stream_id: 81_002
        })

      {:ok, view, html} = live(conn, ~p"/watch/movie/#{movie_a.id}")

      assert html =~ ~s(data-source-failover-enabled="true")
      assert html =~ ~s(id="source-failover-status")

      render_hook(view, "request_source_failover", %{
        "content_id" => movie_a.id,
        "position" => 93.75,
        "reason" => "network exhausted",
        "request_id" => "player-failover-1"
      })

      assert_push_event(view, "source_failover", payload)
      assert payload.content_id == movie_b.id
      assert payload.provider_id == provider_b.id
      assert payload.request_id == "player-failover-1"
      assert payload.provider_name == "Fonte B"
      assert payload.resume_time == 93.75
      assert payload.failover_count == 1
      assert payload.stream_type == "mp4"
      assert payload.stream_url =~ "/api/stream/proxy?token="
      assert payload.proxy_url == payload.stream_url

      render_hook(view, "request_source_failover", %{
        "content_id" => movie_b.id,
        "position" => 100,
        "reason" => "second source failed",
        "request_id" => "player-failover-2"
      })

      assert_push_event(view, "source_failover_unavailable", %{
        message: "Nenhuma outra fonte está disponível agora.",
        request_id: "player-failover-2"
      })
    end

    test "keeps failover disabled for torrent swarm playback", %{conn: conn, user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          provider_type: "torrent",
          is_active: true
        })

      movie = movie_fixture(provider, %{name: "Torrent sem troca URL-only"})
      info_hash = :crypto.strong_rand_bytes(20) |> Base.encode16(case: :lower)

      _stream =
        %TorrentStream{}
        |> TorrentStream.changeset(%{
          info_hash: info_hash,
          magnet_uri: "magnet:?xt=urn:btih:#{info_hash}",
          source_slug: "test",
          movie_id: movie.id
        })
        |> Repo.insert!()

      html = conn |> get(~p"/watch/movie/#{movie.id}") |> html_response(200)
      refute html =~ ~s(data-source-failover-enabled="true")
    end

    test "close player returns to safe return path", %{conn: conn, user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          is_system: false,
          provider_type: "xtream",
          is_active: true
        })

      movie = movie_fixture(provider, %{name: "Returnable Movie"})

      {:ok, view, html} =
        live(conn, ~p"/watch/movie/#{movie.id}?return_to=/browse/movies/#{movie.id}")

      return_path = "/browse/movies/#{movie.id}"

      assert html =~ ~s(id="player-close-btn")
      assert html =~ "player-safe-top"
      assert html =~ "player-flash-stack"
      assert html =~ "size-12"

      assert {:error, {:redirect, %{status: 302, to: ^return_path}}} =
               render_hook(view, "close_player", %{})
    end

    test "close player ignores unsafe return path", %{conn: conn, user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          is_system: false,
          provider_type: "xtream",
          is_active: true
        })

      movie = movie_fixture(provider, %{name: "Unsafe Return Movie"})

      {:ok, view, _html} = live(conn, ~p"/watch/movie/#{movie.id}?return_to=//evil.test")
      return_path = "/providers/#{provider.id}/movies"

      assert {:error, {:redirect, %{status: 302, to: ^return_path}}} =
               render_hook(view, "close_player", %{})
    end

    test "adjusts subtitle sync from the player settings menu", %{conn: conn, user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          is_system: false,
          provider_type: "xtream",
          is_active: true
        })

      movie = movie_fixture(provider, %{name: "Filme com legenda"})

      {:ok, view, html} = live(conn, ~p"/watch/movie/#{movie.id}")

      assert html =~ ~s(id="subtitle-sync-controls")
      assert html =~ ~s(id="subtitle-sync-value")
      assert html =~ "0s"

      render_click(view, "adjust_subtitle_offset", %{"delta" => "500"})

      assert_push_event(view, "subtitle_offset_changed", %{offset_ms: 500})
      assert Streamix.Accounts.get_user!(user.id).subtitle_offset_ms == 500

      # The player is a client-owned media island (`phx-update="ignore"`).
      # VideoPlayer consumes the pushed event and updates the label without
      # replacing the active media engine during a LiveView patch.
      assert Process.alive?(view.pid)

      render_click(view, "reset_subtitle_offset")

      assert_push_event(view, "subtitle_offset_changed", %{offset_ms: 0})
      assert Streamix.Accounts.get_user!(user.id).subtitle_offset_ms == 0
    end

    test "torrent buffering gate keeps a safe-area-aware close button visible" do
      html =
        render_component(&StreamixWeb.PlayerComponents.torrent_swarm_gate/1,
          content: %{title: "Torrent Movie", name: "Torrent Movie"},
          status_url: "/api/torrent/status/demo",
          on_close: "close_player"
        )

      assert html =~ ~s(id="torrent-swarm-close-btn")
      assert html =~ "player-safe-corner"
      assert html =~ "size-12"
      assert html =~ ~s(aria-label="Fechar player")
    end

    test "owned episode opens with series subtitle metadata", %{conn: conn, user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "private",
          is_system: false,
          provider_type: "xtream",
          is_active: true
        })

      series = series_content_fixture(provider, %{name: "Bleach [L]"})

      season =
        %Season{}
        |> Season.changeset(%{
          season_number: 1,
          name: "Temporada 1",
          series_id: series.id
        })
        |> Repo.insert!()

      catalog_item = catalog_item_fixture("episode", provider.id)

      episode =
        %Episode{}
        |> Episode.changeset(%{
          episode_id: System.unique_integer([:positive]),
          episode_num: 1,
          title: "S01E01",
          container_extension: "mp4",
          season_id: season.id
        })
        |> Ecto.Changeset.put_change(:catalog_item_id, catalog_item.id)
        |> Repo.insert!()

      {:ok, _view, html} = live(conn, ~p"/watch/episode/#{episode.id}")

      assert html =~ "S01E01"
      assert html =~ "Bleach [L] - T1:E1"

      # The in-player episodes panel lists the season and marks this one.
      document = LazyHTML.from_document(html)

      assert [current] =
               document
               |> LazyHTML.query("#player-episodes-panel a[aria-current='true']")
               |> LazyHTML.attribute("href")

      assert current == ~p"/watch/episode/#{episode.id}"
    end
  end

  describe "24h station mode" do
    setup :register_and_log_in_user

    setup %{user: user} do
      subscription_fixture(user, plan_fixture())

      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      on_air = movie_fixture(provider, %{name: "No Ar", duration_secs: 3_600})
      following = movie_fixture(provider, %{name: "Depois", duration_secs: 3_600})

      started = DateTime.add(DateTime.utc_now(), -600, :second)

      station =
        %Station{}
        |> Station.changeset(%{
          slug: "teste-24h",
          name: "Teste 24h",
          query: "x"
        })
        |> Repo.insert!()
        |> Station.program_changeset(
          [
            %{"movie_id" => on_air.id, "duration" => 3_600, "title" => "No Ar"},
            %{"movie_id" => following.id, "duration" => 3_600, "title" => "Depois"}
          ],
          started
        )
        |> Repo.update!()

      %{station: station, on_air: on_air, following: following}
    end

    test "tunes in mid-film with the station badge and keeps the library untouched",
         %{conn: conn, user: user, on_air: on_air} do
      {:ok, view, html} = live(conn, ~p"/watch/movie/#{on_air.id}?station=teste-24h&t=1")

      assert has_element?(view, "#player-station-badge", "Teste 24h")
      assert has_element?(view, "#player-station-badge", "A seguir: Depois")

      # The film on air starts from the clock, not from the stale link.
      [start_at] = Regex.run(~r/data-start-at="(\d+)"/, html, capture: :all_but_first)
      assert String.to_integer(start_at) in 599..605

      render_hook(view, "progress_update", %{"current_time" => 700, "duration" => 3_600})

      key = AccountsFixtures.library_key_fixture(user)
      assert Library.get_watch_progress_map(key, "movie", [on_air.id]) == %{}
      assert Library.list_watch_history(key) == []

      assert {:error, {:redirect, %{to: "/stations"}}} = render_hook(view, "close_player", %{})
    end

    test "follows the station to its next film", %{
      conn: conn,
      on_air: on_air,
      following: following
    } do
      {:ok, view, _html} = live(conn, ~p"/watch/movie/#{on_air.id}?station=teste-24h")

      slot = %{item: %{"movie_id" => following.id}, offset: 0}
      send(view.pid, {:station_slot, "teste-24h", slot})

      expected = "/watch/movie/#{following.id}?station=teste-24h&t=0"
      assert_redirect(view, expected)
    end

    test "a series station plays its episode without the series' own next episode",
         %{conn: conn, user: user} do
      provider =
        provider_fixture(user, %{
          visibility: "global",
          is_system: true,
          provider_type: "xtream",
          is_active: true
        })

      series = series_content_fixture(provider, %{name: "Chaves"})

      season =
        %Season{}
        |> Season.changeset(%{season_number: 1, name: "T1", series_id: series.id})
        |> Repo.insert!()

      [first, _second] =
        for n <- 1..2 do
          %Episode{}
          |> Episode.changeset(%{
            episode_id: System.unique_integer([:positive]),
            episode_num: n,
            title: "Episódio #{n}",
            container_extension: "mp4",
            season_id: season.id
          })
          |> Ecto.Changeset.put_change(
            :catalog_item_id,
            catalog_item_fixture("episode", provider.id).id
          )
          |> Repo.insert!()
        end

      %Station{}
      |> Station.changeset(%{
        slug: "chaves-teste",
        name: "Chaves 24h",
        query: "Chaves",
        kind: "series",
        series_tmdb_ids: ["47"]
      })
      |> Repo.insert!()
      |> Station.program_changeset(
        [
          %{
            "type" => "episode",
            "content_id" => first.id,
            "duration" => 1_500,
            "title" => "Chaves",
            "subtitle" => "T1:E1"
          },
          %{
            "type" => "episode",
            "content_id" => 999_999,
            "duration" => 1_500,
            "title" => "Chaves",
            "subtitle" => "T3:E9"
          }
        ],
        DateTime.add(DateTime.utc_now(), -120, :second)
      )
      |> Repo.update!()

      {:ok, view, html} = live(conn, ~p"/watch/episode/#{first.id}?station=chaves-teste")

      assert has_element?(view, "#player-station-badge", "Chaves 24h")
      assert has_element?(view, "#player-station-badge", "A seguir: Chaves · T3:E9")
      [start_at] = Regex.run(~r/data-start-at="(\d+)"/, html, capture: :all_but_first)
      assert String.to_integer(start_at) in 119..125
      refute html =~ ~s(data-next-episode="{)
    end

    test "an unknown station plays the film as usual", %{conn: conn, on_air: on_air} do
      {:ok, view, _html} = live(conn, ~p"/watch/movie/#{on_air.id}?station=nao-existe")
      refute has_element?(view, "#player-station-badge")
    end
  end
end
