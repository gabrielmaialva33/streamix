defmodule Streamix.Repo.Migrations.CreateSealedLibrary do
  @moduledoc """
  Watch history and favorites sealed with a per-user key that only the user's
  password (or a live session secret held by the client) can open. See
  docs/privacy.md.

  The plaintext `watch_progress` and `favorites` tables remain only as the
  source of `Streamix.Library.LegacyImport`.
  """

  use Ecto.Migration

  def change do
    create table(:library_keys, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :salt, :binary, null: false
      add :iterations, :integer, null: false
      add :wrapped_key, :binary, null: false

      timestamps(type: :utc_datetime)
    end

    # Only the owner's key can tell which content a row points at:
    # `item_digest` is an HMAC under that key and `sealed` is AES-256-GCM
    # ciphertext. Nothing here references catalog_items, and there are no
    # plaintext timestamps: when something was watched or favorited lives
    # inside `sealed` too, so it cannot be matched against other records.
    create table(:sealed_watch_progress) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :item_digest, :binary, null: false
      add :sealed, :binary, null: false
    end

    create unique_index(:sealed_watch_progress, [:user_id, :item_digest])

    create table(:sealed_favorites) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :item_digest, :binary, null: false
      add :sealed, :binary, null: false
    end

    create unique_index(:sealed_favorites, [:user_id, :item_digest])

    # When a sync replaces a catalog item, sealed rows that point at it are
    # moved by their owner's next read. No foreign keys: the replaced item is
    # deleted right after, and a successor may itself be replaced later
    # (CatalogItemRedirect.record/1 re-points the chain).
    create table(:catalog_item_redirects, primary_key: false) do
      add :catalog_item_id, :bigint, primary_key: true
      add :successor_id, :bigint, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:catalog_item_redirects, [:successor_id])
  end
end
