defmodule Streamix.Repo.Migrations.CreateAnimezeySyncItems do
  use Ecto.Migration

  # What the Animezey sync last saw of each title in a category listing. A
  # listing page describes 100 titles in one request, so an unchanged
  # `fingerprint` saves the request that reads the title's files.
  # `external_id` is `movies.stream_id` or `series.series_id`, by `kind`.
  def change do
    create table(:animezey_sync_items) do
      add :provider_id, references(:providers, on_delete: :delete_all), null: false
      add :category, :string, null: false
      add :media_key, :string, null: false
      add :kind, :string, null: false
      add :external_id, :integer, null: false
      add :fingerprint, :string
      add :detailed_at, :utc_datetime
      add :last_seen_at, :utc_datetime, null: false
    end

    create unique_index(:animezey_sync_items, [:provider_id, :category, :media_key])
    create index(:animezey_sync_items, [:provider_id, :kind, :external_id])
  end
end
