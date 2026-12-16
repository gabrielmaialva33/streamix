defmodule Streamix.Iptv.Content.CanonicalCards do
  @moduledoc """
  Order-independent partitions of a complete, already-visible candidate set.

  TMDB identities join all their localized titles first. A title/year group
  without TMDB joins an identity only when exactly one identity is compatible.
  Undated groups are assigned last, again only when unambiguous. Missing data
  never bridges two conflicting works; ambiguous groups keep their own card.
  This produces a transitive partition without arrival-order tie breaking.
  """
  alias Streamix.Iptv.Content.VariantCards

  def collapse(rows) do
    {identified, unassigned} = Enum.split_with(rows, &(tmdb(&1) != nil))
    {dated, undated} = Enum.split_with(unassigned, &(VariantCards.release_year(&1) != nil))
    groups = Enum.group_by(identified, &{:tmdb, tmdb(&1)})
    groups = attach(groups, Enum.group_by(dated, &title_key/1), :dated)
    groups = attach(groups, Enum.group_by(undated, &title_key/1), :undated)
    Enum.map(groups, fn {_key, variants} -> Enum.max_by(variants, &score/1) end)
  end

  defp attach(groups, pending, phase) do
    index = index(groups)

    assignments =
      Enum.map(pending, fn {key, rows} -> {key, rows, destination(key, index, phase)} end)

    ambiguous = ambiguous_undated_anchors(assignments, index.undated)

    Enum.reduce(assignments, groups, fn {key, variants, destination}, acc ->
      destination = if MapSet.member?(ambiguous, destination), do: key, else: destination || key
      Map.update(acc, destination, variants, &(variants ++ &1))
    end)
  end

  # Assess all proposed dated attachments together. An undated TMDB anchor
  # is evidence of identity, but cannot decide which of two remakes its
  # title-only copies belong to. Keep those groups separate in that case.
  defp ambiguous_undated_anchors(assignments, undated) do
    assignments
    |> Enum.reduce(%{}, fn
      {{:title, _title, year}, _rows, destination}, acc when not is_nil(year) ->
        if MapSet.member?(undated, destination),
          do: Map.update(acc, destination, MapSet.new([year]), &MapSet.put(&1, year)),
          else: acc

      _, acc ->
        acc
    end)
    |> Enum.filter(fn {_key, years} -> MapSet.size(years) > 1 end)
    |> MapSet.new(fn {key, _years} -> key end)
  end

  defp destination({:title, title, year}, index, phase) do
    title_ids = Map.get(index.titles, title, MapSet.new())

    candidates =
      if phase == :dated do
        year_ids = Map.get(index.years, year, MapSet.new())

        MapSet.union(
          MapSet.intersection(title_ids, year_ids),
          MapSet.intersection(title_ids, index.undated)
        )
      else
        title_ids
      end

    case MapSet.to_list(candidates) do
      [key] -> key
      _ -> nil
    end
  end

  defp destination(_key, _index, _phase), do: nil

  defp index(groups) do
    Enum.reduce(groups, %{titles: %{}, years: %{}, undated: MapSet.new()}, fn {key, rows}, acc ->
      years =
        rows |> Enum.map(&VariantCards.release_year/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

      titles =
        rows |> Enum.map(&title/1) |> Enum.filter(&VariantCards.reliable_title?/1) |> Enum.uniq()

      %{
        titles: add_keys(acc.titles, titles, key),
        years: add_keys(acc.years, years, key),
        undated: if(years == [], do: MapSet.put(acc.undated, key), else: acc.undated)
      }
    end)
  end

  defp add_keys(index, values, key),
    do:
      Enum.reduce(values, index, fn value, acc ->
        Map.update(acc, value, MapSet.new([key]), &MapSet.put(&1, key))
      end)

  defp title_key(row) do
    title = title(row)

    if VariantCards.reliable_title?(title),
      do: {:title, title, VariantCards.release_year(row)},
      else: {:item, row.id}
  end

  defp title(row), do: VariantCards.normalize_title(row.title || row.name)
  defp tmdb(%{tmdb_id: value}) when is_binary(value) and value != "", do: value
  defp tmdb(_), do: nil

  defp score(row) do
    {if(tmdb(row), do: 1, else: 0), if(VariantCards.release_year(row), do: 1, else: 0),
     numeric_rating(row.rating), row.id}
  end

  defp numeric_rating(%Decimal{} = rating), do: Decimal.to_float(rating)
  defp numeric_rating(rating) when is_number(rating), do: rating * 1.0
  defp numeric_rating(_), do: 0.0
end
