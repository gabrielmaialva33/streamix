defmodule Streamix.Repo.Migrations.CreateGenresAndPeople do
  use Ecto.Migration

  def change do
    create table(:genres) do
      add :name, :citext, null: false

      # Canonical genres carry a stable slug and their display order. Rows
      # without a slug are raw provider names, remapped and deleted by
      # `Streamix.Catalog.canonicalize_genres/0`.
      add :slug, :string
      add :position, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:genres, [:name])
    create unique_index(:genres, [:slug])

    create index(:genres, ["name gin_trgm_ops"], using: :gin, name: :genres_name_trgm_idx)

    create table(:people) do
      add :name, :citext, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:people, [:name])

    create index(:people, ["name gin_trgm_ops"], using: :gin, name: :people_name_trgm_idx)

    # Movie junction tables
    create table(:movie_genres, primary_key: false) do
      add :movie_id, references(:movies, on_delete: :delete_all), null: false, primary_key: true
      add :genre_id, references(:genres, on_delete: :delete_all), null: false, primary_key: true
    end

    create index(:movie_genres, [:genre_id])

    create table(:movie_credits) do
      add :movie_id, references(:movies, on_delete: :delete_all), null: false
      add :person_id, references(:people, on_delete: :delete_all), null: false
      add :role, :string, null: false
      add :position, :integer, default: 0
    end

    create unique_index(:movie_credits, [:movie_id, :person_id, :role])
    create index(:movie_credits, [:person_id])

    create constraint(:movie_credits, :movie_credits_role_check,
             check: "role IN ('cast', 'director', 'writer', 'producer')"
           )

    # Series junction tables
    create table(:series_genres, primary_key: false) do
      add :series_id, references(:series, on_delete: :delete_all), null: false, primary_key: true
      add :genre_id, references(:genres, on_delete: :delete_all), null: false, primary_key: true
    end

    create index(:series_genres, [:genre_id])

    create table(:series_credits) do
      add :series_id, references(:series, on_delete: :delete_all), null: false
      add :person_id, references(:people, on_delete: :delete_all), null: false
      add :role, :string, null: false
      add :position, :integer, default: 0
    end

    create unique_index(:series_credits, [:series_id, :person_id, :role])
    create index(:series_credits, [:person_id])

    create constraint(:series_credits, :series_credits_role_check,
             check: "role IN ('cast', 'director', 'writer', 'producer')"
           )
  end
end
