defmodule Streamix.Repo.Migrations.CreateSeries do
  use Ecto.Migration

  @details_pending """
  tmdb_details_at IS NULL AND tmdb_id IS NOT NULL \
  AND (plot IS NULL OR plot = '' OR title IS NULL OR title = '')\
  """

  def change do
    create table(:series) do
      add :series_id, :integer, null: false
      add :name, :text, null: false
      add :title, :text
      add :year, :integer
      add :cover, :text
      add :rating, :decimal
      add :plot, :text
      add :youtube_trailer, :text
      add :tmdb_id, :string
      add :anilist_id, :integer
      add :tomato_id, :integer
      add :dub_available, :boolean, default: false, null: false
      add :tagline, :text
      add :content_rating, :string
      add :gindex_path, :text
      add :tmdb_searched_at, :utc_datetime
      add :tmdb_miss_reason, :string

      # `tmdb_searched_at` records that we looked for a match; this one records
      # that the matched record's details were read. Without it a title TMDB has
      # no pt-BR overview for would be fetched again on every run.
      add :tmdb_details_at, :utc_datetime

      # NULL means "not fetched yet"; an empty array means "TMDB has none".
      add :tmdb_genre_ids, {:array, :integer}
      add :tmdb_keyword_ids, {:array, :integer}

      # One key per title, shared by every provider's copy of it.
      add :variant_key, :string, size: 512, generated: variant_key()
      add :provider_id, references(:providers, on_delete: :delete_all), null: false

      # Composite: an item and its catalog row always belong to the same provider.
      add :catalog_item_id,
          references(:catalog_items,
            with: [provider_id: :provider_id],
            name: :series_catalog_item_provider_fk,
            on_delete: :delete_all
          ),
          null: false

      timestamps(type: :utc_datetime)
    end

    create index(:series, [:provider_id])
    create unique_index(:series, [:provider_id, :series_id])
    create index(:series, [:year])
    create index(:series, [:rating])
    create index(:series, [:gindex_path])
    create index(:series, [:provider_id, :name])
    create unique_index(:series, [:catalog_item_id])
    create index(:series, [:catalog_item_id, :provider_id])

    create index(:series, [:anilist_id],
             where: "anilist_id IS NOT NULL",
             name: :series_anilist_id_idx
           )

    create index(:series, [:tomato_id],
             where: "tomato_id IS NOT NULL",
             name: :series_tomato_id_idx
           )

    create index(:series, ["name gin_trgm_ops"], using: :gin, name: :series_name_trgm_idx)

    create index(:series, ["title gin_trgm_ops"], using: :gin, name: :series_title_trgm_idx)

    # Partial indexes over exactly what each enrichment worker selects: a row
    # leaves the index once enriched, so it shrinks as the backlog drains.
    create index(:series, [:id],
             where: "tmdb_searched_at IS NULL",
             name: :series_tmdb_match_pending_idx
           )

    create index(:series, [:id], where: @details_pending, name: :series_tmdb_details_pending_idx)

    create index(:series, [:tmdb_id],
             where: "tmdb_genre_ids IS NULL AND tmdb_id IS NOT NULL",
             name: :series_pending_tmdb_genres_idx
           )

    create index(:series, [:tmdb_id],
             where: "tmdb_keyword_ids IS NULL AND tmdb_id IS NOT NULL",
             name: :series_pending_tmdb_keywords_idx
           )

    create index(:series, [:tmdb_keyword_ids], using: :gin)

    create index(:series, [:variant_key, desc: :id],
             name: :series_variant_key_id_idx,
             include: [:provider_id, :catalog_item_id]
           )

    create index(:series, [:tmdb_id], where: "tmdb_id IS NOT NULL")
  end

  # Immutable on purpose: changing application code must never change the
  # meaning of an already-applied migration.
  defp variant_key do
    """
    ALWAYS AS (CASE
      WHEN nullif(tmdb_id, '') IS NOT NULL THEN 'tmdb:' || tmdb_id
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
