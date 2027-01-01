defmodule Streamix.Iptv.Sync.OrphanCleanupTest do
  # The cleanup transaction locks content, join, and catalog tables in sequence.
  # Running it beside other sandboxed sync tests can create a PostgreSQL lock cycle.
  use Streamix.DataCase, async: false

  import Streamix.AccountsFixtures
  import Streamix.IptvFixtures

  alias Streamix.Iptv.{CatalogItem, Category, Movie, Series}
  alias Streamix.Iptv.Sync.{ContentUpsert, OrphanCleanup}
  alias Streamix.Repo

  test "deletes missing content and its catalog/category rows inside one provider scope" do
    provider = provider_fixture(user_fixture())
    other_provider = provider_fixture(user_fixture())
    kept = movie_fixture(provider, %{stream_id: 8_001})
    removed = movie_fixture(provider, %{stream_id: 8_002})
    other = movie_fixture(other_provider, %{stream_id: 8_002})
    category = category_fixture(provider, "vod")

    Repo.insert_all("item_categories", [
      %{catalog_item_id: kept.catalog_item_id, category_id: category.id},
      %{catalog_item_id: removed.catalog_item_id, category_id: category.id}
    ])

    assert OrphanCleanup.delete(provider.id, [kept.stream_id],
             schema: Movie,
             stream_id_field: :stream_id
           ) == 1

    assert Repo.get(Movie, kept.id)
    refute Repo.get(Movie, removed.id)
    assert Repo.get(Movie, other.id)
    refute Repo.get(CatalogItem, removed.catalog_item_id)

    assert Repo.aggregate(
             from(
               assoc in "item_categories",
               where: assoc.catalog_item_id == ^removed.catalog_item_id
             ),
             :count
           ) == 0
  end

  test "deletes more rows than fit in one batch" do
    provider = provider_fixture(user_fixture())
    now = DateTime.utc_now(:second)
    ids = ContentUpsert.pre_create_catalog_items(1_201, "movie", provider.id, now)

    rows =
      for {catalog_item_id, stream_id} <- Enum.with_index(ids, 1) do
        %{
          stream_id: stream_id,
          name: "Movie #{stream_id}",
          provider_id: provider.id,
          catalog_item_id: catalog_item_id,
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(Movie, rows)

    assert OrphanCleanup.delete(provider.id, [7], schema: Movie, stream_id_field: :stream_id) ==
             1_200

    assert [%{stream_id: 7}] = Repo.all(where(Movie, provider_id: ^provider.id))
    assert Repo.aggregate(where(CatalogItem, provider_id: ^provider.id), :count) == 1
  end

  test "refuses an unfiltered delete when the upstream list is empty" do
    provider = provider_fixture(user_fixture())
    first = series_content_fixture(provider, %{series_id: 9_001})
    second = series_content_fixture(provider, %{series_id: 9_002})

    assert_raise ArgumentError, ~r/refusing to delete every/, fn ->
      OrphanCleanup.delete(provider.id, [], schema: Series, stream_id_field: :series_id)
    end

    assert Repo.get(Series, first.id)
    assert Repo.get(Series, second.id)
    assert Repo.get(CatalogItem, first.catalog_item_id)
    assert Repo.get(CatalogItem, second.catalog_item_id)
  end

  test "supports series ids and clears a provider only when full delete is explicit" do
    provider = provider_fixture(user_fixture())
    first = series_content_fixture(provider, %{series_id: 9_001})
    second = series_content_fixture(provider, %{series_id: 9_002})

    assert OrphanCleanup.delete(provider.id, [],
             schema: Series,
             stream_id_field: :series_id,
             allow_full_delete: true
           ) == 2

    refute Repo.get(Series, first.id)
    refute Repo.get(Series, second.id)
    refute Repo.get(CatalogItem, first.catalog_item_id)
    refute Repo.get(CatalogItem, second.catalog_item_id)
  end

  defp category_fixture(provider, type) do
    %Category{}
    |> Category.changeset(%{
      provider_id: provider.id,
      external_id: "category-#{System.unique_integer([:positive])}",
      name: "Cleanup Category",
      type: type
    })
    |> Repo.insert!()
  end
end
