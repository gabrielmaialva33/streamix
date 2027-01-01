defmodule Streamix.Iptv.Content.TmdbMatch do
  @moduledoc """
  Undoes a TMDB match that turned out to be another work.

  A wrong `tmdb_id` brings a whole set of values with it: tagline, content
  rating, cast, pictures and, in a series, the name and synopsis of every
  episode. They go together, and the rows become eligible again for the jobs
  that search and read TMDB. What the supplier lists (name, year, poster,
  synopsis) stays.
  """

  import Ecto.Query

  alias Streamix.Iptv.{
    Episode,
    Movie,
    MovieAsset,
    MovieCredit,
    Season,
    Series,
    SeriesAsset,
    SeriesCredit
  }

  alias Streamix.Repo

  # A forgotten genre list hands the genre links back to the supplier's own
  # genres, which the next sync writes.
  @cleared [
    tmdb_id: nil,
    tmdb_searched_at: nil,
    tmdb_miss_reason: nil,
    tmdb_details_at: nil,
    tmdb_genre_ids: nil,
    tmdb_keyword_ids: nil,
    tagline: nil,
    content_rating: nil,
    rating: nil,
    youtube_trailer: nil
  ]

  @cleared_episode [
    tmdb_id: nil,
    tmdb_enriched: false,
    tmdb_title: nil,
    name: nil,
    plot: nil,
    still_path: nil,
    air_date: nil,
    rating: nil,
    duration_secs: nil
  ]

  @doc "Forgets the match of these rows and returns how many there were."
  @spec forget(:movies | :series, [integer()]) :: {:ok, non_neg_integer()}
  def forget(_kind, []), do: {:ok, 0}

  def forget(:movies, ids) do
    Repo.transaction(fn ->
      Repo.delete_all(from(c in MovieCredit, where: c.movie_id in ^ids))
      Repo.delete_all(from(a in MovieAsset, where: a.movie_id in ^ids))

      {count, _rows} =
        Repo.update_all(from(m in Movie, where: m.id in ^ids), set: [{:imdb_id, nil} | @cleared])

      count
    end)
  end

  def forget(:series, ids) do
    Repo.transaction(fn ->
      seasons = from(s in Season, where: s.series_id in ^ids)

      Repo.delete_all(from(c in SeriesCredit, where: c.series_id in ^ids))
      Repo.delete_all(from(a in SeriesAsset, where: a.series_id in ^ids))

      Repo.update_all(
        from(e in Episode, where: e.season_id in subquery(select(seasons, [s], s.id))),
        set: @cleared_episode
      )

      Repo.update_all(seasons, set: [tmdb_details_at: nil])
      {count, _rows} = Repo.update_all(from(s in Series, where: s.id in ^ids), set: @cleared)
      count
    end)
  end
end
