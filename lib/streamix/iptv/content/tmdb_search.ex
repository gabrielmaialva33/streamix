defmodule Streamix.Iptv.Content.TmdbSearch do
  @moduledoc """
  Finds the TMDB id of a stored movie or series from its listed name.

  The release year is part of the question and of the check on each answer: a
  result whose year is more than one away from the known one is another work.
  """

  alias Streamix.Iptv.Content.ListedTitle
  alias Streamix.Iptv.{Movie, Series, TmdbClient}

  @spec find(Movie.t() | Series.t()) :: String.t() | nil
  def find(%{year: year} = content) do
    case content.title || content.name do
      title when is_binary(title) and title != "" ->
        {query, year} = ListedTitle.search_term(title, year)
        search(content, query, year)

      _blank ->
        nil
    end
  end

  defp search(content, query, year) do
    with {:ok, %{"results" => results}} when is_list(results) <- request(content, query, year),
         %{"id" => id} <- Enum.find(results, &year_matches?(release_date(content, &1), year)) do
      to_string(id)
    else
      _other -> nil
    end
  end

  defp request(%Movie{} = movie, query, year),
    do: TmdbClient.search_movie(query, year: year, profile: profile(movie))

  defp request(%Series{} = series, query, year),
    do: TmdbClient.search_series(query, year: year, profile: profile(series))

  defp release_date(%Movie{}, result), do: result["release_date"]
  defp release_date(%Series{}, result), do: result["first_air_date"]

  defp profile(%{gindex_path: path}) when is_binary(path) and path != "", do: :gindex
  defp profile(_content), do: :default

  defp year_matches?(_date, nil), do: true

  defp year_matches?(date, year) when is_binary(date) do
    case Integer.parse(date) do
      {result_year, _rest} -> abs(result_year - year) <= 1
      :error -> false
    end
  end

  defp year_matches?(_date, _year), do: false
end
