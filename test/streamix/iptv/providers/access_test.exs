defmodule Streamix.Iptv.AccessTest do
  use Streamix.DataCase, async: false

  import Streamix.IptvFixtures

  alias Streamix.{Catalog, Providers, Search}

  # A degraded provider's catalog stays browsable — titles remain visible so
  # users get explicit playback errors instead of the catalog vanishing.
  # Only the operator switch (`is_active`) gates browsing.
  setup do
    embedplay = global_provider_fixture(%{name: "Embedplay", provider_type: :embedplay})
    xtream = global_provider_fixture(%{name: "Xtream"})

    # Distinct titles: search collapses provider variants of one title.
    movie_attrs = %{
      plot: "A hacker learns the truth.",
      stream_icon: "https://image.tmdb.org/t/p/w342/poster.jpg",
      year: Date.utc_today().year
    }

    %{
      embedplay: embedplay,
      embedplay_movie:
        movie_fixture(
          embedplay,
          Map.merge(movie_attrs, %{name: "The Matrix", title: "The Matrix"})
        ),
      xtream_movie:
        movie_fixture(
          xtream,
          Map.merge(movie_attrs, %{name: "Matrix Reloaded", title: "Matrix Reloaded"})
        )
    }
  end

  defp browse_surfaces(ids) do
    %{
      browse_api: Catalog.list_public_catalog_movies([]),
      browse_api_by_type: Catalog.list_public_catalog_movies(provider_type: :embedplay),
      home_featured_shelf: Catalog.list_public_movies(limit: 50),
      new_releases: Catalog.list_new_releases(limit: 50),
      top_10: Catalog.list_top_10_movies(limit: 50),
      recent: Catalog.list_recent("movie", limit: 50),
      search: Search.search_public_movies("Matrix"),
      ranked_hydration: Catalog.list_public_movies_by_ids(ids)
    }
  end

  defp ids_on(surfaces) do
    Map.new(surfaces, fn {surface, movies} -> {surface, MapSet.new(movies, & &1.id)} end)
  end

  test "a degraded provider's movies stay visible on every browse surface",
       %{embedplay_movie: embedplay_movie, xtream_movie: xtream_movie} do
    ids = [embedplay_movie.id, xtream_movie.id]

    for {surface, seen} <- ids_on(browse_surfaces(ids)), surface != :browse_api_by_type do
      assert embedplay_movie.id in seen, "#{surface} should list the healthy provider's movie"
    end

    assert Catalog.count_public_catalog_movies(provider_type: :embedplay) == 1
    assert %{movies_count: 2} = Catalog.get_public_stats(refresh: true)

    {:ok, _provider} = Providers.mark_embedplay_degraded(:no_source_available)

    # Degraded provider's movies remain browsable
    for {surface, seen} <- ids_on(browse_surfaces(ids)), surface != :browse_api_by_type do
      assert embedplay_movie.id in seen,
             "#{surface} should still list a degraded provider's movie"

      assert xtream_movie.id in seen, "#{surface} lost a healthy provider's movie"
    end

    assert Catalog.count_public_catalog_movies(provider_type: :embedplay) == 1
    assert %{movies_count: 2} = Catalog.get_public_stats(refresh: true)
  end

  test "a degraded provider stays in the provider directory and its titles resolve directly",
       %{embedplay: embedplay, embedplay_movie: embedplay_movie} do
    {:ok, _provider} = Providers.mark_embedplay_degraded(:resolver_outdated)

    user = Streamix.AccountsFixtures.user_fixture()

    # Degraded providers remain in the directory — only is_active hides them
    assert embedplay.id in Enum.map(Providers.list_public_providers(), & &1.id)
    assert embedplay.id in Enum.map(Providers.list_visible_providers(user.id), & &1.id)

    assert %{id: id, provider: %{health_status: :degraded, is_active: true}} =
             Catalog.get_public_movie(embedplay_movie.id)

    assert id == embedplay_movie.id
  end

  test "a degraded provider's copy is never offered as an alternative source" do
    degraded = global_provider_fixture(%{name: "Degraded"})
    healthy = global_provider_fixture(%{name: "Healthy"})
    attrs = %{name: "Heat", title: "Heat", tmdb_id: "949"}
    requested = movie_fixture(healthy, attrs)
    copy = movie_fixture(degraded, attrs)

    variant_ids = fn ->
      requested |> Streamix.Playback.list_movie_variants(nil) |> Enum.map(& &1.id)
    end

    assert copy.id in variant_ids.()

    degraded |> Ecto.Changeset.change(health_status: :degraded) |> Streamix.Repo.update!()

    refute copy.id in variant_ids.()
  end

  test "the operator switch still hides a healthy provider", %{
    embedplay: embedplay,
    embedplay_movie: embedplay_movie
  } do
    {:ok, _provider} = Providers.update_provider(embedplay, %{is_active: false})

    refute embedplay_movie.id in MapSet.new(Catalog.list_public_catalog_movies([]), & &1.id)
    refute embedplay.id in Enum.map(Providers.list_public_providers(), & &1.id)
  end
end
