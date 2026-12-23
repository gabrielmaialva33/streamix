defmodule Streamix.Repo.Migrations.CreateCategories do
  use Ecto.Migration

  def change do
    create table(:categories) do
      add :external_id, :string, null: false
      add :name, :string, null: false
      add :type, :string, null: false
      add :is_adult, :boolean, default: false, null: false
      add :parent_id, references(:categories, on_delete: :nilify_all)
      add :provider_id, references(:providers, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime)
    end

    create index(:categories, [:provider_id, :type])
    create index(:categories, [:parent_id])
    create unique_index(:categories, [:provider_id, :external_id, :type])
    create index(:categories, [:provider_id, :is_adult])

    create index(:categories, ["name gin_trgm_ops"], using: :gin, name: :categories_name_trgm_idx)

    create constraint(:categories, :categories_type_check,
             check: "type IN ('live', 'vod', 'series')"
           )
  end
end
