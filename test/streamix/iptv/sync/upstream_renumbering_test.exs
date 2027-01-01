defmodule Streamix.Iptv.Sync.UpstreamRenumberingTest do
  use Streamix.DataCase, async: true

  import Streamix.AccountsFixtures
  import Streamix.IptvFixtures

  alias Streamix.Iptv.{CatalogItemRedirect, Movie, Series}
  alias Streamix.Iptv.Sync.Normalizers
  alias Streamix.Iptv.Sync.UpstreamRenumbering

  @movies [schema: Movie, stream_id_field: :stream_id, attrs_fn: &Normalizers.Movie.attrs/3]
  @series [schema: Series, stream_id_field: :series_id, attrs_fn: &Normalizers.Series.attrs/3]

  setup do
    %{provider: provider_fixture(user_fixture())}
  end

  defp movie(provider, stream_id, name, attrs \\ %{}) do
    movie_fixture(
      provider,
      Map.merge(%{stream_id: stream_id, name: name, title: name, year: nil, tmdb_id: nil}, attrs)
    )
  end

  defp series(provider, series_id, name) do
    series_content_fixture(provider, %{series_id: series_id, name: name, title: name, year: nil})
  end

  defp listed_movie(stream_id, name), do: %{"stream_id" => stream_id, "name" => name}
  defp listed_series(series_id, name), do: %{"series_id" => series_id, "name" => name}

  test "a title listed under a new id keeps its row and catalog item", %{provider: provider} do
    shrek =
      movie(provider, 1, "Shrek", %{dead_since: DateTime.utc_now(:second)})

    result =
      UpstreamRenumbering.reconcile([listed_movie(901, "Shrek - 2001")], provider.id, @movies)

    assert %{moved: 1, merged: 0, parked: 0, renumbered?: false} = result
    moved = Repo.get!(Movie, shrek.id)
    assert moved.stream_id == 901
    assert moved.catalog_item_id == shrek.catalog_item_id
    refute moved.dead_since
  end

  test "extra rows of a title redirect to the one that stays", %{provider: provider} do
    bare = movie(provider, 1, "Shrek")
    enriched = movie(provider, 2, "Shrek", %{tmdb_id: "808"})
    other = movie(provider, 3, "Shrek")

    assert %{moved: 1, merged: 2} =
             UpstreamRenumbering.reconcile([listed_movie(901, "Shrek")], provider.id, @movies)

    assert Repo.get!(Movie, enriched.id).stream_id == 901

    assert CatalogItemRedirect.successors([bare.catalog_item_id, other.catalog_item_id]) == %{
             bare.catalog_item_id => enriched.catalog_item_id,
             other.catalog_item_id => enriched.catalog_item_id
           }
  end

  test "a row still listed under its id absorbs the stale copies", %{provider: provider} do
    current = movie(provider, 901, "Shrek")
    stale = movie(provider, 1, "Shrek", %{tmdb_id: "808"})

    assert %{moved: 0, merged: 1, parked: 0} =
             UpstreamRenumbering.reconcile([listed_movie(901, "Shrek")], provider.id, @movies)

    assert CatalogItemRedirect.successors([stale.catalog_item_id]) ==
             %{stale.catalog_item_id => current.catalog_item_id}
  end

  test "prefers the same variant over another one of the title", %{provider: provider} do
    dubbed = movie(provider, 1, "Shrek")
    subtitled = movie(provider, 2, "Shrek [L]")

    UpstreamRenumbering.reconcile(
      [listed_movie(901, "Shrek [L] - 2001"), listed_movie(902, "Shrek - 2001")],
      provider.id,
      @movies
    )

    assert Repo.get!(Movie, dubbed.id).stream_id == 902
    assert Repo.get!(Movie, subtitled.id).stream_id == 901
  end

  test "the year decides between remakes, and without one nothing is guessed", %{
    provider: provider
  } do
    dated = movie(provider, 1, "Duna", %{year: 2021})
    undated = movie(provider, 2, "Duna")

    UpstreamRenumbering.reconcile(
      [listed_movie(901, "Duna - 1984"), listed_movie(902, "Duna - 2021")],
      provider.id,
      @movies
    )

    assert Repo.get!(Movie, dated.id).stream_id == 902
    assert Repo.get!(Movie, undated.id).stream_id == 2
    assert CatalogItemRedirect.successors([undated.catalog_item_id]) == %{}
  end

  test "a wrong TMDB year does not separate a row from its only candidate", %{provider: provider} do
    movie = movie(provider, 1, "Vida Remota", %{year: 2020, tmdb_id: "99530"})

    UpstreamRenumbering.reconcile(
      [listed_movie(901, "Vida Remota 2016")],
      provider.id,
      @movies
    )

    assert Repo.get!(Movie, movie.id).stream_id == 901
  end

  test "two titles that trade ids trade them back", %{provider: provider} do
    shrek = series(provider, 1, "Shrek")
    duna = series(provider, 2, "Duna")

    assert %{moved: 2, parked: 2} =
             UpstreamRenumbering.reconcile(
               [listed_series(1, "Duna"), listed_series(2, "Shrek")],
               provider.id,
               @series
             )

    assert Repo.get!(Series, shrek.id).series_id == 2
    assert Repo.get!(Series, duna.id).series_id == 1
  end

  test "a single new title under a known id is a correction", %{provider: provider} do
    movie = movie(provider, 1, "Shrk")

    assert %{moved: 0, merged: 0, parked: 0, renumbered?: false} =
             UpstreamRenumbering.reconcile([listed_movie(1, "Shrek")], provider.id, @movies)

    assert Repo.get!(Movie, movie.id).stream_id == 1
  end

  test "in a renumbering, a row whose title is gone does not become another title", %{
    provider: provider
  } do
    rows = for n <- 1..60, do: series(provider, n, "Show #{letters(n)}")
    gone = series(provider, 61, "Cancelled")

    listed = for n <- 1..60, do: listed_series(n + 1, "Show #{letters(n)}")

    assert %{moved: 60, parked: 60, renumbered?: true} =
             UpstreamRenumbering.reconcile(listed, provider.id, @series)

    for {row, n} <- Enum.with_index(rows, 1) do
      assert Repo.get!(Series, row.id).series_id == n + 1
    end

    assert Repo.get!(Series, gone.id).series_id == -gone.id
  end

  test "placeholder titles and other providers are left alone", %{provider: provider} do
    placeholder = movie(provider, 1, "+18 XXX")
    other = movie(provider_fixture(user_fixture()), 1, "Shrek")

    assert %{moved: 0, merged: 0, parked: 0} =
             UpstreamRenumbering.reconcile(
               [listed_movie(901, "+18 XXX"), listed_movie(902, "Shrek")],
               provider.id,
               @movies
             )

    assert Repo.get!(Movie, placeholder.id).stream_id == 1
    assert Repo.get!(Movie, other.id).stream_id == 1
  end

  # Names told apart by letters: a trailing number could read as a year.
  defp letters(n), do: <<?a + div(n, 26), ?a + rem(n, 26)>>
end
