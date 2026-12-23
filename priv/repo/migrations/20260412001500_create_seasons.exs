defmodule Streamix.Repo.Migrations.CreateSeasons do
  use Ecto.Migration

  def change do
    create table(:seasons) do
      add :season_number, :integer, null: false
      add :name, :string
      add :cover, :text
      add :air_date, :date
      add :overview, :text
      add :episode_count, :integer, default: 0

      # TMDB returns a whole season's episodes in one request, so the season is
      # the unit of bookkeeping: an episode TMDB does not carry would otherwise
      # put its season back in the queue every night.
      add :tmdb_details_at, :utc_datetime
      add :series_id, references(:series, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime)
    end

    create index(:seasons, [:series_id])
    create unique_index(:seasons, [:series_id, :season_number])

    create index(:seasons, [:id],
             where: "tmdb_details_at IS NULL",
             name: :seasons_tmdb_details_pending_idx
           )
  end
end
