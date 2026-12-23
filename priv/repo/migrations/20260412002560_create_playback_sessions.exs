defmodule Streamix.Repo.Migrations.CreatePlaybackSessions do
  use Ecto.Migration

  def change do
    create table(:playback_sessions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :session_id, :string, null: false

      # Stable per-tab identifier sent by the browser on socket connect. A
      # reconnect or same-tab navigation supersedes the previous session of
      # the same client instead of counting as a second screen.
      add :client_id, :string

      # Never written: a session records that a screen is in use, not what it
      # plays (docs/privacy.md).
      add :content_type, :string
      add :content_id, :integer
      add :status, :string, null: false, default: "active"
      add :started_at, :utc_datetime, null: false
      add :last_seen_at, :utc_datetime, null: false
      add :ended_at, :utc_datetime
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create index(:playback_sessions, [:user_id, :status])
    create index(:playback_sessions, [:last_seen_at])
    create unique_index(:playback_sessions, [:session_id])

    create index(:playback_sessions, [:user_id, :client_id],
             where: "status = 'active'",
             name: :playback_sessions_active_client_index
           )

    create constraint(:playback_sessions, :playback_sessions_status_check,
             check: "status IN ('active', 'ended')"
           )
  end
end
