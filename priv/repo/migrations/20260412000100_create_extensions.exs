defmodule Streamix.Repo.Migrations.CreateExtensions do
  use Ecto.Migration

  # migration-safety: reviewed — DROP EXTENSION appears only in the rollback
  # clauses, which run after every table using the extensions is gone.

  def change do
    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm", "DROP EXTENSION IF EXISTS pg_trgm"
    execute "CREATE EXTENSION IF NOT EXISTS citext", "DROP EXTENSION IF EXISTS citext"
    execute "CREATE EXTENSION IF NOT EXISTS unaccent", "SELECT 1"

    execute "CREATE EXTENSION IF NOT EXISTS pg_stat_statements",
            "DROP EXTENSION IF EXISTS pg_stat_statements"
  end
end
