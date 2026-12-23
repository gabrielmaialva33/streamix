defmodule Streamix.Repo.Migrations.CreateProviders do
  use Ecto.Migration

  def change do
    create table(:providers) do
      add :name, :string, null: false
      add :url, :string, null: false
      add :username, :string
      add :password, :string
      add :urls, {:array, :string}, default: [], null: false
      add :is_active, :boolean, default: true, null: false
      add :sync_status, :string, default: "idle"
      add :visibility, :string, default: "private", null: false
      add :is_system, :boolean, default: false, null: false
      add :provider_type, :string, default: "xtream"

      # Sync counters
      add :live_channels_count, :integer, default: 0
      add :movies_count, :integer, default: 0
      add :series_count, :integer, default: 0

      # Sync timestamps
      add :live_synced_at, :utc_datetime
      add :vod_synced_at, :utc_datetime
      add :series_synced_at, :utc_datetime
      add :epg_synced_at, :utc_datetime
      add :epg_sync_interval_hours, :integer, default: 6

      # `is_active` is the operator's switch. `health_status` is set and cleared
      # automatically when playback through a provider is systematically failing,
      # so recovery can never re-enable a provider an operator turned off.
      add :health_status, :string, null: false, default: "healthy"
      add :degraded_at, :utc_datetime
      add :degraded_reason, :string

      # Operator-only switches, never cast from user params. See
      # docs/xtream-direct-playback.md, docs/xtream-live-hls.md,
      # docs/xtream-domain-whitelist.md and docs/games-today.md.
      add :direct_client_playback, :boolean, null: false, default: false
      add :probe_live_delivery, :boolean, null: false, default: false
      add :send_x_domain, :boolean, null: false, default: false
      add :games_enabled, :boolean, null: false, default: false

      # Server info and Animezey (the column keeps its GIndex-era name)
      add :server_info, :map
      add :gindex_url, :string

      add :user_id, references(:users, on_delete: :delete_all)

      timestamps(type: :utc_datetime)
    end

    create index(:providers, [:user_id])
    create unique_index(:providers, [:user_id, :url, :username])
    create index(:providers, [:visibility, :is_system, :is_active])
    create index(:providers, [:provider_type])

    # Partial index — active public providers (catalog queries)
    create index(:providers, [:visibility, :is_system],
             where: "is_active = true",
             name: :providers_active_catalog_idx
           )

    create unique_index(:providers, [:provider_type],
             where: "provider_type = 'embedplay' AND is_system = true",
             name: :providers_embedplay_system_unique
           )

    create unique_index(:providers, [:url],
             where: "provider_type = 'embed' AND is_system = true",
             name: :providers_embed_system_url_unique
           )

    create constraint(:providers, :providers_health_status_check,
             check: "health_status IN ('healthy', 'degraded')"
           )

    create constraint(:providers, :providers_visibility_check,
             check: "visibility IN ('global', 'public', 'private')"
           )

    create constraint(:providers, :providers_provider_type_check,
             check: "provider_type IN ('xtream', 'animezey', 'torrent', 'embedplay', 'embed')"
           )

    # JSONB GIN indexes — query JSON fields without full table scan
    create index(:providers, ["server_info jsonb_path_ops"],
             using: :gin,
             name: :providers_server_info_gin
           )
  end
end
