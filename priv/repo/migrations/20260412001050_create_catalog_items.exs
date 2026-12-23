defmodule Streamix.Repo.Migrations.CreateCatalogItems do
  use Ecto.Migration

  def change do
    create table(:content_source_groups) do
      add :content_type, :string, null: false
      add :canonical_key, :string, null: false
      add :canonical_title, :string
      add :canonical_year, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:content_source_groups, [:content_type, :canonical_key])

    create constraint(:content_source_groups, :content_source_groups_valid_type,
             check: "content_type IN ('live_channel', 'movie', 'series', 'episode')"
           )

    create table(:catalog_items) do
      add :content_type, :string, null: false
      add :provider_id, references(:providers, on_delete: :delete_all), null: false

      add :source_group_id, references(:content_source_groups)
      add :source_match_method, :string
      add :source_match_confidence, :smallint
      add :source_verified_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    # `(id, content_type)` lets trending / favorites joins answer the
    # `content_type = 'movie'` predicate without an extra Filter step
    # after the `(id, provider_id)` index scan. The standalone
    # `[:content_type]` and `[:provider_id]` indexes were never picked
    # by the planner in prod (idx_scan = 0) — both removed.
    create index(:catalog_items, [:id, :content_type])
    create unique_index(:catalog_items, [:id, :provider_id])

    create index(:catalog_items, [:provider_id, :id],
             name: :catalog_items_provider_id_id_idx,
             include: [:content_type]
           )

    # Planner-friendly per-content_type anti-joins in Streamix.Iptv.Sync.Cleanup,
    # without scanning unrelated content types or sorting by id.
    create index(:catalog_items, [:provider_id, :content_type, :id],
             name: :catalog_items_provider_id_content_type_id_idx
           )

    create index(:catalog_items, [:content_type, :id], name: :catalog_items_content_type_id_idx)

    create index(:catalog_items, [:source_group_id])

    create constraint(:catalog_items, :catalog_items_source_confidence_range,
             check: "source_match_confidence IS NULL OR source_match_confidence BETWEEN 0 AND 100"
           )

    create constraint(:catalog_items, :catalog_items_source_match_method,
             check:
               "source_match_method IS NULL OR source_match_method IN ('tmdb', 'imdb', 'anilist', 'tomato', 'title_year', 'manual')"
           )

    create constraint(:catalog_items, :catalog_items_source_link_complete,
             check: """
             (source_group_id IS NULL AND source_match_method IS NULL AND source_match_confidence IS NULL AND source_verified_at IS NULL)
             OR
             (source_group_id IS NOT NULL AND source_match_method IS NOT NULL AND source_match_confidence IS NOT NULL)
             """
           )

    create constraint(:catalog_items, :catalog_items_content_type_check,
             check: "content_type IN ('live_channel', 'movie', 'series', 'episode')"
           )
  end
end
