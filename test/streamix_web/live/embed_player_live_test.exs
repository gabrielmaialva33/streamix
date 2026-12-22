defmodule StreamixWeb.EmbedPlayerLiveTest do
  use StreamixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Streamix.AccountsFixtures
  import Streamix.IptvFixtures

  alias Streamix.{Billing, Repo}
  alias Streamix.Iptv.{CatalogItem, Episode, Season}

  setup do
    original = Application.get_env(:streamix, :embed_providers, [])
    Application.put_env(:streamix, :embed_providers, Keyword.put(original, :enabled, true))
    on_exit(fn -> Application.put_env(:streamix, :embed_providers, original) end)

    user = user_fixture()
    grant_global_catalog!(user)
    provider = global_provider_fixture()
    movie = movie_fixture(provider, %{name: "Filme embed", tmdb_id: "550"})

    %{user: user, provider: provider, movie: movie}
  end

  test "movie picker offers both embeds and the manual choice opens Viduki", %{
    conn: conn,
    user: user,
    movie: movie
  } do
    {:ok, view, _html} = live(log_in_user(conn, user), ~p"/browse/movies/#{movie.id}")

    assert has_element?(view, "[id='source-option-embed:bingeapi']", "BingeAPI")
    assert has_element?(view, "[id='source-option-embed:viduki']", "Viduki")

    view
    |> element("[id='source-option-embed:viduki']")
    |> render_click()

    assert_redirect(view, "/watch/movie/#{movie.id}?source=embed%3Aviduki")
  end

  test "episode picker offers embeds and direct manual selection renders BingeAPI", %{
    conn: conn,
    user: user,
    provider: provider
  } do
    series = series_content_fixture(provider, %{tmdb_id: "1399"})
    season = create_season!(series, 2)
    episode = create_episode!(season, provider, 3)

    {:ok, details, _html} =
      live(log_in_user(conn, user), "/browse/series/#{series.id}/episode/#{episode.id}")

    assert has_element?(details, "[id='source-option-embed:bingeapi:#{episode.id}']", "BingeAPI")
    assert has_element?(details, "[id='source-option-embed:viduki:#{episode.id}']", "Viduki")

    {:ok, player, html} =
      live(
        log_in_user(conn, user),
        "/watch/episode/#{episode.id}?source=embed%3Abingeapi"
      )

    assert html =~ ~s(id="embed-player-frame")
    refute html =~ ~s(id="video-player-container")

    assert has_element?(
             player,
             "#embed-player-frame[src='https://bingeapi.st/embed/tv/1399/2/3']"
           )

    assert has_element?(player, "#embed-player-container[data-external-id='1399']")
    assert has_element?(player, "#embed-player-container[data-season='2']")
    assert has_element?(player, "#embed-player-container[data-episode='3']")
  end

  test "a legacy failover request never leaves the manually selected provider", %{
    conn: conn,
    user: user,
    movie: movie
  } do
    {:ok, view, html} =
      live(log_in_user(conn, user), "/watch/movie/#{movie.id}?source=embed%3Abingeapi")

    assert html =~ "https://bingeapi.st/embed/movie/550"

    render_hook(view, "request_source_failover", %{
      "content_id" => movie.id,
      "position" => 42,
      "reason" => "embed error",
      "request_id" => "manual-only"
    })

    assert_push_event(view, "source_failover_unavailable", %{
      request_id: "manual-only",
      message: "A troca automática de fonte está desativada."
    })

    refute_push_event(view, "source_failover", _payload)

    assert has_element?(
             view,
             "#embed-player-frame[src='https://bingeapi.st/embed/movie/550']"
           )
  end

  test "unknown source keeps catalog playback and automatic failover is disabled", %{
    conn: conn,
    user: user,
    movie: movie
  } do
    {:ok, _view, html} =
      live(log_in_user(conn, user), "/watch/movie/#{movie.id}?source=embed%3Aunknown")

    assert html =~ ~s(id="video-player-container")
    assert html =~ ~s(data-source-failover-enabled="false")
    refute html =~ ~s(id="embed-player-frame")
  end

  defp grant_global_catalog!(user) do
    unique = System.unique_integer([:positive])

    plan =
      Billing.ensure_plan!(%{
        name: "Global Embed Test #{unique}",
        slug: "global-embed-test-#{unique}",
        description: "Global embed test access",
        price_cents: 0,
        currency: "USD",
        billing_interval: "month",
        active: true,
        grants_global_access: true,
        features: %{global_catalog: true}
      })

    Billing.ensure_manual_subscription!(user, plan, %{
      status: "active",
      starts_at: DateTime.utc_now(:second),
      external_reference: "global-embed-test:#{unique}"
    })
  end

  defp create_season!(series, season_number) do
    %Season{}
    |> Season.changeset(%{
      season_number: season_number,
      name: "Temporada #{season_number}",
      series_id: series.id
    })
    |> Repo.insert!()
  end

  defp create_episode!(season, provider, episode_num) do
    catalog_item =
      %CatalogItem{}
      |> CatalogItem.changeset(%{content_type: "episode", provider_id: provider.id})
      |> Repo.insert!()

    %Episode{}
    |> Episode.changeset(%{
      episode_id: System.unique_integer([:positive]),
      episode_num: episode_num,
      title: "Episódio #{episode_num}",
      name: "Episódio #{episode_num}",
      season_id: season.id,
      catalog_item_id: catalog_item.id,
      tmdb_enriched: true
    })
    |> Repo.insert!()
  end
end
