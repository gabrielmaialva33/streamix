defmodule Streamix.Iptv.Sync.Series.Enrichment do
  @moduledoc """
  Series metadata enrichment from detailed Xtream info and TMDB fallback search.

  A TMDB id the panel lists outranks ours, which comes from a search by title.
  Some panels give it in `info`, others only inside the episode titles
  ("Yellowstone 2018 - S01E0001 - TMDB ID: 73586").
  """

  alias Streamix.Iptv.Content.{TmdbMatch, TmdbSearch}
  alias Streamix.Iptv.Series
  alias Streamix.Repo

  @title_tmdb_id ~r/\s*[-–]?\s*TMDB ID:\s*(\d+)\s*$/iu

  @doc """
  Updates missing series metadata from a detailed provider response, and drops
  the stored TMDB match when the panel lists another one.
  """
  def update_series_from_info(%Series{} = series, %{} = response) do
    info = if is_map(response["info"]), do: response["info"], else: %{}
    listed = listed_tmdb_id(info, response["episodes"])
    series = drop_contradicted_match(series, listed)

    attrs =
      %{}
      |> maybe_update(:tmdb_id, tmdb_id(series, listed), series.tmdb_id)
      |> maybe_update(:plot, info["plot"], series.plot)
      |> maybe_update(:youtube_trailer, info["youtube_trailer"], series.youtube_trailer)

    if map_size(attrs) > 0 do
      series
      |> Ecto.Changeset.change(attrs)
      |> Repo.update()
    else
      :ok
    end
  end

  @doc "An episode title without the TMDB id some panels append to it."
  @spec strip_tmdb_id(term()) :: term()
  def strip_tmdb_id(title) when is_binary(title), do: String.replace(title, @title_tmdb_id, "")
  def strip_tmdb_id(title), do: title

  defp drop_contradicted_match(%Series{tmdb_id: stored} = series, listed)
       when is_binary(listed) and is_binary(stored) and stored not in ["", listed] do
    {:ok, _count} = TmdbMatch.forget(:series, [series.id])
    Repo.reload!(series)
  end

  defp drop_contradicted_match(series, _listed), do: series

  defp tmdb_id(%Series{tmdb_id: stored} = series, nil) when stored in [nil, ""],
    do: TmdbSearch.find(series)

  defp tmdb_id(_series, listed), do: listed

  defp listed_tmdb_id(info, episodes) do
    positive_id(info["tmdb_id"]) || positive_id(info["tmdb"]) || episodes_tmdb_id(episodes)
  end

  # Only when every episode that names an id names the same one.
  defp episodes_tmdb_id(episodes) when is_map(episodes) do
    ids =
      for {_season, list} when is_list(list) <- episodes,
          %{"title" => title} when is_binary(title) <- list,
          [_match, id] <- [Regex.run(@title_tmdb_id, title)],
          uniq: true,
          do: id

    case ids do
      [id] -> positive_id(id)
      _none_or_conflicting -> nil
    end
  end

  defp episodes_tmdb_id(_episodes), do: nil

  defp positive_id(value) when is_integer(value) and value > 0, do: Integer.to_string(value)

  defp positive_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} -> positive_id(id)
      _other -> nil
    end
  end

  defp positive_id(_value), do: nil

  defp maybe_update(attrs, _key, nil, _current), do: attrs
  defp maybe_update(attrs, _key, "", _current), do: attrs
  defp maybe_update(attrs, _key, _new, current) when current not in [nil, ""], do: attrs
  defp maybe_update(attrs, key, new, _current), do: Map.put(attrs, key, new)
end
