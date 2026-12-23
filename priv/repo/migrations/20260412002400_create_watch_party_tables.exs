defmodule Streamix.Repo.Migrations.CreateWatchPartyTables do
  use Ecto.Migration

  def change do
    create table(:watch_party_rooms) do
      add :invite_code, :string, null: false
      add :host_user_id, references(:users, on_delete: :delete_all), null: false
      add :catalog_item_id, references(:catalog_items, on_delete: :delete_all), null: false
      add :status, :string, null: false, default: "active"
      add :max_participants, :integer, null: false, default: 10
      add :settings, :map, default: %{}
      add :ended_at, :utc_datetime
      add :ended_reason, :string
      add :source_type, :string
      add :source_id, :bigint
      add :playback_state, :string, null: false, default: "paused"
      add :playback_position, :float, null: false, default: 0.0
      add :playback_buffering, :boolean, null: false, default: false
      add :playback_version, :bigint, null: false, default: 0
      add :playback_updated_at, :utc_datetime_usec
      add :last_activity_at, :utc_datetime_usec, null: false, default: fragment("now()")

      timestamps(type: :utc_datetime)
    end

    create unique_index(:watch_party_rooms, [:invite_code])
    create index(:watch_party_rooms, [:host_user_id])
    create index(:watch_party_rooms, [:status])

    # Partial index — only active rooms for invite lookups
    create index(:watch_party_rooms, [:invite_code],
             where: "status = 'active'",
             name: :watch_party_rooms_active_invite_idx
           )

    create constraint(:watch_party_rooms, :watch_party_rooms_status_check,
             check: "status IN ('active', 'ended')"
           )

    create index(:watch_party_rooms, [:catalog_item_id])

    create index(:watch_party_rooms, [:status, :last_activity_at],
             name: :watch_party_rooms_status_activity_idx
           )

    # One active room per host and content makes room creation idempotent.
    create unique_index(:watch_party_rooms, [:host_user_id, :catalog_item_id],
             where: "status = 'active'",
             name: :watch_party_rooms_host_content_active_unique
           )

    create constraint(:watch_party_rooms, :watch_party_rooms_source_type_check,
             check: """
             source_type IS NULL OR
             source_type IN ('live_channel', 'movie', 'episode', 'gindex', 'gindex_episode', 'torrent')
             """
           )

    create constraint(:watch_party_rooms, :watch_party_rooms_source_ref_check,
             check: """
             (source_type IS NULL AND source_id IS NULL) OR
             (source_type IS NOT NULL AND source_id IS NOT NULL AND source_id > 0)
             """
           )

    create constraint(:watch_party_rooms, :watch_party_rooms_playback_state_check,
             check: "playback_state IN ('playing', 'paused')"
           )

    create constraint(:watch_party_rooms, :watch_party_rooms_playback_values_check,
             check: "playback_position >= 0 AND playback_version >= 0"
           )

    # JSONB GIN for settings queries
    create index(:watch_party_rooms, ["settings jsonb_path_ops"],
             using: :gin,
             name: :watch_party_rooms_settings_gin
           )

    create table(:watch_party_participants) do
      add :room_id, references(:watch_party_rooms, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :role, :string, null: false, default: "viewer"
      add :joined_at, :utc_datetime, null: false
      add :left_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:watch_party_participants, [:room_id])
    create index(:watch_party_participants, [:user_id])

    create unique_index(:watch_party_participants, [:room_id, :user_id],
             where: "left_at IS NULL",
             name: :watch_party_participants_active_unique
           )

    create constraint(:watch_party_participants, :watch_party_participants_role_check,
             check: "role IN ('host', 'viewer')"
           )

    # Messages — TimescaleDB hypertable (append-only time-series chat)
    create table(:watch_party_messages, primary_key: false) do
      add :id, :bigserial
      add :room_id, references(:watch_party_rooms, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :content, :text, null: false
      add :type, :string, null: false, default: "text"

      add :inserted_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    execute(
      "SELECT create_hypertable('watch_party_messages', 'inserted_at', chunk_time_interval => INTERVAL '1 day')",
      "SELECT 1"
    )

    create index(:watch_party_messages, [:room_id, :inserted_at])

    create constraint(:watch_party_messages, :watch_party_messages_type_check,
             check: "type IN ('text', 'reaction', 'system')"
           )

    # Compress messages older than 7 days
    execute(
      """
      ALTER TABLE watch_party_messages SET (
        timescaledb.compress,
        timescaledb.compress_segmentby = 'room_id',
        timescaledb.compress_orderby = 'inserted_at DESC'
      )
      """,
      "ALTER TABLE watch_party_messages SET (timescaledb.compress = false)"
    )

    execute(
      "SELECT add_compression_policy('watch_party_messages', INTERVAL '7 days')",
      "SELECT remove_compression_policy('watch_party_messages', if_exists => true)"
    )

    # Retention: discard messages older than 90 days
    execute(
      "SELECT add_retention_policy('watch_party_messages', INTERVAL '90 days')",
      "SELECT remove_retention_policy('watch_party_messages', if_exists => true)"
    )
  end
end
