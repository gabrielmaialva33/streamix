defmodule Streamix.Repo.Migrations.CreateTmdbKeywords do
  use Ecto.Migration

  # TMDB keywords are the community-curated tags ("time travel", "heist",
  # "based on novel") that the 24 canonical genres are too coarse to express.
  # The ids live on each copy, in `tmdb_keyword_ids`.
  def change do
    create table(:tmdb_keywords, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :name, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end
  end
end
