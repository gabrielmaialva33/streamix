defmodule Streamix.Repo.Migrations.CreateUsers do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :email, :citext, null: false
      add :hashed_password, :string, null: false
      add :confirmed_at, :utc_datetime
      add :role_id, references(:roles, on_delete: :restrict), null: false
      add :show_adult_content, :boolean, null: false, default: false
      add :locale, :string, null: false, default: "pt_BR"
      add :subtitles_enabled, :boolean, null: false, default: true
      add :subtitle_language, :string, null: false, default: "pt-BR"
      add :subtitle_offset_ms, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:email])
    create index(:users, [:role_id])

    create constraint(:users, :users_locale_supported, check: "locale IN ('pt_BR', 'en')")

    create constraint(:users, :subtitle_offset_ms_range,
             check: "subtitle_offset_ms BETWEEN -600000 AND 600000"
           )
  end
end
