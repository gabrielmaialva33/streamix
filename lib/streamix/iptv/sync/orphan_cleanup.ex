defmodule Streamix.Iptv.Sync.OrphanCleanup do
  @moduledoc """
  Removes provider content that disappeared from an upstream catalog.

  Each batch is one transaction, so a content row never outlives its catalog
  item or the other way around. The whole pass is not: a supplier that reimports
  its library orphans tens of thousands of rows at once, and deleting them in a
  single statement runs into the query timeout on every sync, so nothing would
  ever be removed.
  """

  import Ecto.Query, warn: false

  alias Streamix.Iptv.CatalogItem
  alias Streamix.Repo

  @batch_size 500

  @doc """
  Deletes the provider rows whose upstream stream id is no longer present.

  An empty `current_stream_ids` means "upstream listed nothing". That is
  indistinguishable from a flaky panel returning `200 []`, and running the
  delete unfiltered would wipe the provider's whole catalog — which cascades
  through `catalog_items` into every user's favorites, watch progress and
  watch-party rooms, unrecoverably (a later re-sync mints new ids). So the
  unfiltered form is refused unless the caller opts in with
  `allow_full_delete: true`, which is meant for deliberate provider teardown.
  """
  @spec delete(pos_integer(), [integer()], keyword()) :: non_neg_integer()
  def delete(provider_id, current_stream_ids, opts) do
    schema = Keyword.fetch!(opts, :schema)
    stream_id_field = Keyword.fetch!(opts, :stream_id_field)
    guard_full_delete!(provider_id, schema, current_stream_ids, opts)

    current = MapSet.new(current_stream_ids)

    # Compared here and not with `NOT IN`: that is a list of tens of thousands
    # of ids checked against as many rows.
    schema
    |> where([content], content.provider_id == ^provider_id)
    |> select([content], {content.id, field(content, ^stream_id_field), content.catalog_item_id})
    |> Repo.all()
    |> Enum.reject(fn {_id, stream_id, _catalog_item_id} ->
      MapSet.member?(current, stream_id)
    end)
    |> Enum.chunk_every(@batch_size)
    |> Enum.reduce(0, fn batch, deleted -> deleted + delete_batch!(schema, batch) end)
  end

  defp guard_full_delete!(provider_id, schema, [], opts) do
    if Keyword.get(opts, :allow_full_delete, false) do
      :ok
    else
      raise ArgumentError,
            "refusing to delete every #{inspect(schema)} row of provider #{provider_id}: " <>
              "the upstream catalog listed no stream ids. Pass allow_full_delete: true " <>
              "to intentionally clear a provider."
    end
  end

  defp guard_full_delete!(_provider_id, _schema, _current_stream_ids, _opts), do: :ok

  defp delete_batch!(schema, batch) do
    ids = Enum.map(batch, fn {id, _stream_id, _catalog_item_id} -> id end)

    catalog_item_ids =
      for {_id, _stream_id, catalog_item_id} <- batch, catalog_item_id, do: catalog_item_id

    result =
      Repo.transact(fn ->
        delete_category_associations(catalog_item_ids)
        {count, _} = Repo.delete_all(from(content in schema, where: content.id in ^ids))
        delete_catalog_items(catalog_item_ids)
        {:ok, count}
      end)

    case result do
      {:ok, count} -> count
      {:error, reason} -> raise "orphan cleanup transaction failed: #{inspect(reason)}"
    end
  end

  defp delete_category_associations([]), do: :ok

  defp delete_category_associations(catalog_item_ids) do
    from(assoc in "item_categories", where: assoc.catalog_item_id in ^catalog_item_ids)
    |> Repo.delete_all()

    :ok
  end

  defp delete_catalog_items([]), do: :ok

  defp delete_catalog_items(catalog_item_ids) do
    from(item in CatalogItem, where: item.id in ^catalog_item_ids)
    |> Repo.delete_all()

    :ok
  end
end
