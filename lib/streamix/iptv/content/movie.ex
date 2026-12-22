defmodule Streamix.Iptv.Movie do
  @moduledoc """
  Schema for VOD movies.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias Streamix.Iptv.Content.EnrichmentFields

  alias Streamix.Iptv.{
    Assets,
    CatalogItem,
    Genre,
    MovieAsset,
    MovieCredit,
    Provider,
    XtreamClient
  }

  alias Streamix.Iptv.Streaming.ProviderEndpoints

  @type t :: %__MODULE__{}

  schema "movies" do
    # Virtual scoring column populated by
    # `Streamix.Iptv.RankedSearch.apply/3`. `nil` in non-search queries;
    # otherwise an integer where higher = more relevant.
    field :rank_score, :integer, virtual: true

    # Virtual columns populated by `Streamix.Iptv.Content.TorrentMovies` listing
    # queries — best seeder count and top quality across this movie's
    # `torrent_streams`. `nil` outside the torrent catalog.
    field :torrent_seeders, :integer, virtual: true
    field :torrent_quality, :string, virtual: true

    field :stream_id, :integer
    field :name, :string
    field :title, :string
    field :year, :integer
    field :stream_icon, :string
    field :rating, :decimal
    field :plot, :string
    field :container_extension, :string
    field :dead_since, :utc_datetime

    # Ids of the item's upstream `sources` (selected with `?source=N`), in
    # the provider's order. Written by the sync; read by the delivery probe.
    field :source_ids, {:array, :integer}
    field :duration_secs, :integer
    field :tmdb_id, :string
    # Written only by Genres.apply_tmdb/3, never provider changesets.
    field :tmdb_genre_ids, {:array, :integer}
    field :tmdb_keyword_ids, {:array, :integer}
    field :imdb_id, :string
    field :variant_key, :string, writable: :never, load_in_query: false
    field :youtube_trailer, :string
    field :tagline, :string
    field :content_rating, :string

    # GIndex-specific fields
    field :gindex_path, :string
    field :gindex_url_cached, :string
    field :gindex_url_expires_at, :utc_datetime

    # TMDB enrichment bookkeeping (populated by the gindex backfill worker)
    field :tmdb_searched_at, :utc_datetime
    field :tmdb_miss_reason, :string

    # Stamped by `Streamix.Workers.TmdbDetailsWorker` once the TMDB *details*
    # endpoint has been read for this row. Distinct from `tmdb_searched_at`,
    # which only records that we looked for a match. Written programmatically,
    # so it is deliberately absent from `@fields`.
    field :tmdb_details_at, :utc_datetime

    # Cached ffprobe output for GIndex content. Populated lazily by the
    # tracks endpoint the first time someone opens the audio menu. Choki
    # content never reads this column (hls.js exposes tracks at runtime).
    field :track_metadata, :map

    belongs_to :provider, Provider
    belongs_to :catalog_item, CatalogItem
    has_many :categories, through: [:catalog_item, :categories]
    many_to_many :genres, Genre, join_through: "movie_genres"
    has_many :credits, MovieCredit
    has_many :assets, MovieAsset

    timestamps(type: :utc_datetime)
  end

  @fields ~w(stream_id name title year stream_icon rating
             plot container_extension duration_secs tmdb_id imdb_id
             youtube_trailer tagline content_rating provider_id catalog_item_id
             gindex_path gindex_url_cached gindex_url_expires_at
             tmdb_searched_at tmdb_miss_reason tmdb_details_at)a

  def changeset(movie, attrs) do
    movie
    |> cast(attrs, @fields)
    |> EnrichmentFields.invalidate_tmdb_genres()
    |> validate_required([:stream_id, :name, :provider_id])
    |> unique_constraint([:provider_id, :stream_id])
    |> foreign_key_constraint(:provider_id)
  end

  @doc """
  Returns backdrop URLs from assets, sorted by position.
  """
  @spec backdrop_urls(t()) :: [String.t()]
  defdelegate backdrop_urls(movie), to: Assets

  @doc """
  Returns image URLs from assets, sorted by position.
  """
  @spec image_urls(t()) :: [String.t()]
  defdelegate image_urls(movie), to: Assets

  @doc """
  Returns true if the movie has any backdrop assets.
  """
  @spec has_backdrops?(t()) :: boolean()
  defdelegate has_backdrops?(movie), to: Assets

  @doc """
  Returns true if the movie has any image assets.
  """
  @spec has_images?(t()) :: boolean()
  defdelegate has_images?(movie), to: Assets

  @doc """
  Builds the stream URL for this movie.
  """
  def stream_url(
        %__MODULE__{stream_id: stream_id, container_extension: ext},
        %Provider{} = provider
      ) do
    extension = ext || "mp4"

    XtreamClient.movie_stream_url(
      ProviderEndpoints.base_url(provider),
      provider.username,
      provider.password,
      stream_id,
      extension
    )
  end
end
