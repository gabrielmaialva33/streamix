defmodule Streamix.Catalog do
  @moduledoc """
  Application boundary for browsing and reading the canonical media catalog.

  Delivery layers use this module for movies, series, episodes, live channels,
  categories, curated shelves, GIndex catalog views, and display metadata.
  The implementation modules under `Streamix.Iptv.*` remain internal details.
  """

  alias Streamix.Iptv.{
    Assets,
    CatalogItem,
    Channels,
    Content.EmbedplayMovies,
    Content.SeriesOps.Reels,
    Content.TorrentMovies,
    ContentRef,
    Movies,
    SeriesOps
  }

  alias Streamix.Iptv.Catalog, as: CatalogStore

  # Home and discovery

  defdelegate get_featured_content(opts \\ []), to: CatalogStore
  defdelegate get_public_stats(opts \\ []), to: CatalogStore
  defdelegate list_new_releases(opts \\ []), to: CatalogStore
  defdelegate list_recent(content_type, opts \\ []), to: CatalogStore
  defdelegate list_top_10_movies(opts \\ []), to: CatalogStore
  defdelegate list_top_10_series(opts \\ []), to: CatalogStore
  defdelegate list_top_rated(content_type, opts \\ []), to: CatalogStore
  defdelegate list_trending(content_type, opts \\ []), to: CatalogStore
  defdelegate list_trending_movies(opts \\ []), to: CatalogStore

  # Categories and visual metadata

  defdelegate backdrop_urls(content), to: Assets
  defdelegate has_images?(content), to: Assets
  defdelegate image_urls(content), to: Assets
  defdelegate list_categories(provider_id, type \\ nil), to: CatalogStore
  defdelegate list_public_categories(opts \\ []), to: CatalogStore

  # Movies

  defdelegate count_public_catalog_movies(opts \\ []), to: Movies, as: :count_public_catalog
  defdelegate fetch_movie_info(movie, opts \\ []), to: Movies, as: :fetch_info
  defdelegate get_movie(id), to: Movies, as: :get
  defdelegate get_movie!(id), to: Movies, as: :get!
  defdelegate get_movie_with_provider!(id), to: Movies, as: :get_with_provider!
  defdelegate get_movies_by_ids(ids), to: Movies, as: :get_by_ids
  defdelegate get_public_movie(id), to: Movies, as: :get_public
  defdelegate list_movies(provider_id, opts \\ []), to: Movies, as: :list
  defdelegate list_public_catalog_movies(opts \\ []), to: Movies, as: :list_public_catalog
  defdelegate list_public_movies(opts \\ []), to: Movies, as: :list_public
  defdelegate list_public_movies_by_ids(ids, opts \\ []), to: Movies, as: :list_public_by_ids
  defdelegate list_visible_movies(user_id, opts \\ []), to: Movies, as: :list_visible

  defdelegate list_visible_movies_by_ids(user_id, ids, opts \\ []),
    to: Movies,
    as: :list_visible_by_ids

  # Series and episodes

  defdelegate count_public_catalog_series(opts \\ []), to: SeriesOps, as: :count_public_catalog
  defdelegate fetch_episode_info(episode), to: SeriesOps
  defdelegate fetch_series_info(series), to: SeriesOps, as: :fetch_info
  defdelegate get_episode_with_context!(id), to: SeriesOps
  defdelegate get_next_episode(episode), to: SeriesOps
  defdelegate get_public_episode(id), to: SeriesOps
  defdelegate get_public_series(id), to: SeriesOps, as: :get_public
  defdelegate get_series!(id), to: SeriesOps, as: :get!
  defdelegate get_series_by_ids(ids), to: SeriesOps, as: :get_by_ids
  defdelegate get_series_with_sync!(id), to: SeriesOps, as: :get_with_sync!
  defdelegate list_public_catalog_series(opts \\ []), to: SeriesOps, as: :list_public_catalog
  defdelegate list_public_series(opts \\ []), to: SeriesOps, as: :list_public

  defdelegate public_series_copy_ids_by_tmdb(tmdb_id), to: SeriesOps, as: :public_copy_ids_by_tmdb

  defdelegate list_public_series_by_ids(ids, opts \\ []),
    to: SeriesOps,
    as: :list_public_by_ids

  defdelegate list_season_episodes(season_id), to: SeriesOps
  defdelegate list_series(provider_id, opts \\ []), to: SeriesOps, as: :list
  defdelegate list_visible_series(user_id, opts \\ []), to: SeriesOps, as: :list_visible

  defdelegate list_visible_series_by_ids(user_id, ids, opts \\ []),
    to: SeriesOps,
    as: :list_visible_by_ids

  # Short dramas: series tagged with a provider `[Reels] ...` category

  defdelegate count_public_reel_series(opts \\ []), to: Reels, as: :count_public
  defdelegate list_public_reel_categories(opts \\ []), to: Reels, as: :list_public_categories
  defdelegate list_public_reel_series(opts \\ []), to: Reels, as: :list_public

  defdelegate list_visible_reel_categories(user_id, opts \\ []),
    to: Reels,
    as: :list_visible_categories

  defdelegate list_visible_reel_series(user_id, opts \\ []), to: Reels, as: :list_visible

  # Live channels

  defdelegate count_public_catalog_channels(opts \\ []), to: Channels, as: :count_public_catalog
  defdelegate get_public_channel(id), to: Channels, as: :get_public
  defdelegate list_live_channels(provider_id, opts \\ []), to: Channels, as: :list
  defdelegate list_public_catalog_channels(opts \\ []), to: Channels, as: :list_public_catalog
  defdelegate list_public_channels(opts \\ []), to: Channels, as: :list_public
  defdelegate list_visible_live_channels(user_id, opts \\ []), to: Channels, as: :list_visible

  @doc "The providers' own 24h live channels a user may watch, grouped by kind."
  defdelegate list_round_the_clock_channels(user_id, opts \\ []),
    to: Channels,
    as: :list_round_the_clock

  # GIndex-backed catalog views

  defdelegate get_gindex_anime_with_seasons(id), to: SeriesOps
  defdelegate get_gindex_series_with_seasons(id), to: SeriesOps, as: :get_gindex_with_seasons
  defdelegate list_gindex_animes(opts \\ []), to: SeriesOps
  defdelegate list_gindex_movies(opts \\ []), to: Movies, as: :list_gindex
  defdelegate list_gindex_series(opts \\ []), to: SeriesOps, as: :list_gindex

  @doc "Returns all GIndex content counts in one catalog query boundary."
  @spec gindex_counts() :: %{
          movies: non_neg_integer(),
          series: non_neg_integer(),
          animes: non_neg_integer()
        }
  def gindex_counts do
    %{
      movies: Movies.count_gindex(),
      series: SeriesOps.count_gindex(),
      animes: SeriesOps.count_gindex_animes()
    }
  end

  # Canonical catalog identity

  defdelegate get_catalog_item_with_content(catalog_item_id), to: CatalogStore
  defdelegate catalog_item_content(item), to: CatalogItem, as: :content
  defdelegate catalog_item_content_icon(item), to: CatalogItem, as: :content_icon
  defdelegate catalog_item_content_name(item), to: CatalogItem, as: :content_name
  defdelegate resolve_catalog_item_id(content_type, content_id), to: ContentRef

  # Embedplay movie ingestion (stable source IDs, no playback URLs)

  defdelegate upsert_embedplay_movie(provider_id, attrs), to: EmbedplayMovies, as: :upsert

  defdelegate embedplay_pending_enrichment(ids), to: EmbedplayMovies, as: :pending_enrichment

  defdelegate embedplay_canary_movie(provider_id, exclude_ids \\ []),
    to: EmbedplayMovies,
    as: :canary_candidate

  # Torrent-backed catalog records

  defdelegate upsert_torrent_movie(provider_id, attrs), to: TorrentMovies, as: :upsert
  defdelegate list_torrent_movies(provider_id, opts \\ []), to: TorrentMovies, as: :list
  defdelegate count_torrent_movies(provider_id, opts \\ []), to: TorrentMovies, as: :count

  defdelegate get_torrent_movie_for_playback(movie_id),
    to: TorrentMovies,
    as: :get_for_playback

  defdelegate torrent_tmdb_ids_by_imdb(imdb_ids, opts \\ []),
    to: TorrentMovies,
    as: :tmdb_ids_by_imdb

  # Recommendation and ingestion support

  defdelegate list_channel_recommendation_candidates(user_id, opts \\ []),
    to: Streamix.Iptv.Channels,
    as: :list_recommendation_candidates

  defdelegate channel_recommendation_category_refs(channels),
    to: Streamix.Iptv.Channels,
    as: :recommendation_category_refs

  defdelegate list_movie_genre_names(ids),
    to: Streamix.Iptv.Movies,
    as: :list_genre_names_for_ids

  defdelegate get_media_track_source(content_type, content_id),
    to: Streamix.Iptv.Content.TrackMetadata,
    as: :get_source

  defdelegate put_media_track_metadata(content_type, content_id, attrs),
    to: Streamix.Iptv.Content.TrackMetadata,
    as: :put

  defdelegate upsert_animezey_movies(provider_id, entries, opts),
    to: Streamix.Iptv.Content.AnimezeyIngest,
    as: :upsert_movies

  defdelegate upsert_animezey_series(provider_id, entries, opts),
    to: Streamix.Iptv.Content.AnimezeyIngest,
    as: :upsert_series

  defdelegate mark_animezey_stale(provider_id, sync_started_at),
    to: Streamix.Iptv.Content.AnimezeyIngest,
    as: :mark_stale

  defdelegate known_animezey_items(provider_id, category, media_keys),
    to: Streamix.Iptv.Content.AnimezeySyncItem,
    as: :known

  defdelegate touch_animezey_items(provider_id, category, media_keys, now),
    to: Streamix.Iptv.Content.AnimezeySyncItem,
    as: :touch

  defdelegate record_animezey_item(provider_id, attrs, now),
    to: Streamix.Iptv.Content.AnimezeySyncItem,
    as: :record

  defdelegate sync_series_details(series), to: Streamix.Iptv.Sync
  defdelegate list_games(user_id, opts \\ []), to: Streamix.Iptv.Games, as: :list

  @doc "Moves the catalog onto the canonical genres; see `Streamix.Iptv.Genres.canonicalize/0`."
  defdelegate canonicalize_genres(), to: Streamix.Iptv.Genres, as: :canonicalize

  @doc "Visible canonical genres with variant-deduplicated counts, cached for 60 seconds."
  defdelegate list_visible_genres(kind, user_id, opts \\ []),
    to: Streamix.Iptv.Genres.Browse,
    as: :list_visible

  @doc "Genres of the Drive (GIndex) catalog with distinct-title counts, cached for 10 minutes."
  defdelegate list_gindex_genres(kind), to: Streamix.Iptv.Genres.Browse, as: :list_gindex

  @doc "The other Drive copies of a GIndex movie's title (same TMDB id)."
  defdelegate list_gindex_movie_versions(movie),
    to: Streamix.Iptv.Content.GindexMovies,
    as: :versions

  @doc "Canonical genre slugs a raw genre or category name means; see `Streamix.Iptv.Genres.Normalizer`."
  defdelegate genre_slugs(raw), to: Streamix.Iptv.Genres.Normalizer, as: :normalize

  @doc "Canonical genre slugs, in first-seen order, for several raw names."
  defdelegate genre_slugs_all(raws), to: Streamix.Iptv.Genres.Normalizer, as: :normalize_all

  @doc "The pt-BR label of a canonical genre slug."
  defdelegate genre_name(slug), to: Streamix.Iptv.Genres.Vocabulary, as: :name

  @doc "Stores TMDB genre ids and applies them to every matching provider copy."
  defdelegate apply_tmdb_genres(kind, tmdb_id, genre_ids),
    to: Streamix.Iptv.Genres,
    as: :apply_tmdb

  @doc "Stores TMDB keywords and credits on every matching provider copy."
  defdelegate apply_tmdb_metadata(kind, tmdb_id, metadata),
    to: Streamix.Iptv.TmdbMetadata,
    as: :apply_tmdb

  @doc "TMDB keyword names by id."
  defdelegate tmdb_keyword_names(ids), to: Streamix.Iptv.TmdbMetadata, as: :keyword_names

  @doc "The closed title-tag vocabulary as data; see `Streamix.Iptv.Tags.Vocabulary.describe/0`."
  defdelegate tag_vocabulary(), to: Streamix.Iptv.Tags.Vocabulary, as: :describe

  @doc "The current tag vocabulary version."
  defdelegate tag_vocabulary_version(), to: Streamix.Iptv.Tags.Vocabulary, as: :version

  @doc "Search documents for up to `limit` titles of a kind that still need tags."
  defdelegate pending_tag_documents(kind, limit), to: Streamix.Iptv.Tags, as: :pending_documents

  @doc "How many titles of a kind still need tags."
  defdelegate pending_tag_count(kind), to: Streamix.Iptv.Tags, as: :pending_count

  @doc "Stores a title's tags, replacing any earlier classification."
  defdelegate put_title_tags(kind, variant_key, facets, model, opts \\ []),
    to: Streamix.Iptv.Tags,
    as: :put

  @doc "Reads a discovery query into genres, decades and tags; see `Streamix.Iptv.Tags.QueryParser`."
  defdelegate parse_discovery_query(query), to: Streamix.Iptv.Tags.QueryParser, as: :parse

  @doc "True when a parsed discovery query has anything to filter or rank on."
  defdelegate discovery_query_structured?(parsed),
    to: Streamix.Iptv.Tags.QueryParser,
    as: :structured?

  @doc "What a parsed discovery query understood, as pt-BR labels."
  defdelegate discovery_query_labels(parsed), to: Streamix.Iptv.Tags.QueryParser, as: :labels

  @doc "The people a text names and the variant keys of their titles; see `Streamix.Iptv.Credits`."
  defdelegate titles_by_people(text), to: Streamix.Iptv.Credits

  @doc "Titles classified so far, per stored kind."
  defdelegate title_tag_counts(), to: Streamix.Iptv.Tags, as: :counts

  @doc "Replaces incremental source genres while preserving TMDB ownership."
  defdelegate put_string_genres(kind, items), to: Streamix.Iptv.Genres
end
