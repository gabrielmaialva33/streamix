defmodule Streamix.Repo.Migrations.CreateMovies do
  use Ecto.Migration

  @details_pending """
  tmdb_details_at IS NULL AND tmdb_id IS NOT NULL \
  AND (plot IS NULL OR plot = '' OR title IS NULL OR title = '')\
  """

  def change do
    create table(:movies) do
      add :stream_id, :integer, null: false
      add :name, :text, null: false
      add :title, :text
      add :year, :integer
      add :stream_icon, :text
      add :rating, :decimal
      add :plot, :text
      add :container_extension, :string
      add :duration_secs, :integer
      add :tmdb_id, :string
      add :imdb_id, :string
      add :youtube_trailer, :text
      add :tagline, :text
      add :content_rating, :string
      add :gindex_path, :text
      add :gindex_url_cached, :text
      add :gindex_url_expires_at, :utc_datetime
      add :tmdb_searched_at, :utc_datetime
      add :tmdb_miss_reason, :string

      # `tmdb_searched_at` records that we looked for a match; this one records
      # that the matched record's details were read. Without it a title TMDB has
      # no pt-BR overview for would be fetched again on every run.
      add :tmdb_details_at, :utc_datetime

      # NULL means "not fetched yet"; an empty array means "TMDB has none".
      add :tmdb_genre_ids, {:array, :integer}
      add :tmdb_keyword_ids, {:array, :integer}

      # Ids of the upstream `sources` (the `?source=N` selector), in order.
      add :source_ids, {:array, :integer}
      add :dead_since, :utc_datetime

      # One key per title, shared by every provider's copy of it.
      add :variant_key, :string, size: 512, generated: variant_key()
      add :track_metadata, :jsonb
      add :provider_id, references(:providers, on_delete: :delete_all), null: false

      # Composite: an item and its catalog row always belong to the same provider.
      add :catalog_item_id,
          references(:catalog_items,
            with: [provider_id: :provider_id],
            name: :movies_catalog_item_provider_fk,
            on_delete: :delete_all
          ),
          null: false

      timestamps(type: :utc_datetime)
    end

    create index(:movies, [:provider_id])
    create unique_index(:movies, [:provider_id, :stream_id])
    create index(:movies, [:year])
    create index(:movies, [:rating])
    create index(:movies, [:gindex_path])
    create index(:movies, [:provider_id, :name])

    create index(:movies, ["name gin_trgm_ops"], using: :gin, name: :movies_name_trgm_idx)

    create index(:movies, ["title gin_trgm_ops"], using: :gin, name: :movies_title_trgm_idx)

    create unique_index(:movies, [:catalog_item_id])
    create index(:movies, [:catalog_item_id, :provider_id])

    # Partial composite covering `list_public_movies` and any
    # `WHERE provider_id = X AND stream_icon IS NOT NULL ORDER BY rating`.
    # Without this, the planner falls back to a Parallel Seq Scan on the
    # whole movies table because none of the existing indexes encode the
    # `stream_icon IS NOT NULL` predicate together with the sort key.
    create index(:movies, [:provider_id, :rating],
             where: "stream_icon IS NOT NULL AND stream_icon <> ''",
             name: :movies_provider_id_rating_partial_idx
           )

    # Partial indexes over exactly what each enrichment worker selects: a row
    # leaves the index once enriched, so it shrinks as the backlog drains.
    create index(:movies, [:id],
             where: "tmdb_searched_at IS NULL",
             name: :movies_tmdb_match_pending_idx
           )

    create index(:movies, [:id], where: @details_pending, name: :movies_tmdb_details_pending_idx)

    create index(:movies, [:tmdb_id],
             where: "tmdb_genre_ids IS NULL AND tmdb_id IS NOT NULL",
             name: :movies_pending_tmdb_genres_idx
           )

    create index(:movies, [:tmdb_id],
             where: "tmdb_keyword_ids IS NULL AND tmdb_id IS NOT NULL",
             name: :movies_pending_tmdb_keywords_idx
           )

    create index(:movies, [:tmdb_keyword_ids], using: :gin)

    create index(:movies, [:variant_key, desc: :id],
             name: :movies_variant_key_id_idx,
             include: [:provider_id, :catalog_item_id]
           )

    create index(:movies, [:tmdb_id],
             where: "tmdb_id IS NOT NULL AND tmdb_id <> ''",
             name: :movies_tmdb_id_idx
           )

    # Torrent ingestion maps a release's IMDb id to the TMDB id the catalog
    # already knows, once per listing page.
    create index(:movies, [:imdb_id], where: "imdb_id IS NOT NULL", name: :movies_imdb_id_idx)

    create index(:movies, [:dead_since], where: "dead_since IS NOT NULL")
  end

  # Immutable on purpose: changing application code must never change the
  # meaning of an already-applied migration.
  defp variant_key do
    """
    ALWAYS AS (CASE
      WHEN nullif(tmdb_id, '') IS NOT NULL THEN 'tmdb:' || tmdb_id
      WHEN regexp_replace(lower(coalesce(title, name)), '[^[:alnum:]]+', '', 'g') = '18xxx'
        THEN 'item:' || id::text
      ELSE 'title:' ||
        lower(
          btrim(
            regexp_replace(
              regexp_replace(
                regexp_replace(
                  regexp_replace(
                    coalesce(title, name),
                    '\\s*\\[[^\\]]+\\]',
                    ' ',
                    'g'
                  ),
                  '\\m(4k|2160p|1080p|720p|hdr10|hdr|dublado|legendado|dual audio|dual-audio|dub|leg|x264|x265|h264|h265|hevc|web-dl|webrip|bluray|blu-ray)\\M',
                  ' ',
                  'gi'
                ),
                '[[:punct:]]+',
                ' ',
                'g'
              ),
              '\\s+',
              ' ',
              'g'
            )
          )
        ) || ':' || coalesce(year::text, '')
    END) STORED
    """
  end
end
