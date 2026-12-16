defmodule Streamix.Iptv.Content.VisibleCardSnapshot do
  @moduledoc """
  Canonical pagination over a complete visibility-filtered metadata snapshot.

  Every request reads identity/sort metadata from the supplied authorized
  query. The signature changes on membership, visibility, filters or ordering
  metadata changes. Warm pages reuse only representative IDs; page hydration
  applies the authorized query again. No inaccessible representative can be
  selected from another user's snapshot. Offset lookup is O(page size), though
  signature validation still scans O(visible candidates) on every request.
  """
  import Ecto.Query
  alias Streamix.Iptv.Content.{CanonicalCards, CardSnapshotCache}
  alias Streamix.Repo

  @fields [:id, :name, :title, :tmdb_id, :year, :rating, :inserted_at]

  def enabled?, do: Application.get_env(:streamix, :canonical_visible_snapshots, false)

  def page(query, scope, opts, select_card_fields, sort_cards) do
    rows =
      query |> select([item], map(item, ^@fields)) |> order_by([item], asc: item.id) |> Repo.all()

    key = {scope, Keyword.get(opts, :sort), :crypto.hash(:sha256, :erlang.term_to_binary(rows))}

    ids =
      case CardSnapshotCache.get(key) do
        {:ok, ids} ->
          ids

        :miss ->
          ids =
            rows
            |> CanonicalCards.collapse()
            |> sort_cards.()
            |> Enum.map(& &1.id)
            |> List.to_tuple()

          :ok = CardSnapshotCache.put(key, ids)
          ids
      end

    page_ids = slice(ids, Keyword.get(opts, :offset, 0), Keyword.get(opts, :limit, 100))
    hydrate(query, page_ids, select_card_fields)
  end

  @doc false
  def slice(ids, offset, limit) when offset >= 0 and limit >= 0 do
    count = min(limit, max(tuple_size(ids) - offset, 0))
    if count == 0, do: [], else: for(index <- offset..(offset + count - 1), do: elem(ids, index))
  end

  defp hydrate(_query, [], _select_card_fields), do: []

  defp hydrate(query, ids, select_card_fields) do
    by_id =
      query
      |> where([item], item.id in ^ids)
      |> select_card_fields.()
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    Enum.flat_map(ids, fn id ->
      case Map.fetch(by_id, id) do
        {:ok, row} -> [row]
        :error -> []
      end
    end)
  end
end
