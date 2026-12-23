defmodule Streamix.Repo.Migrations.CreateLiveChannels do
  use Ecto.Migration

  def change do
    create table(:live_channels) do
      add :stream_id, :integer, null: false
      add :name, :text, null: false
      add :stream_icon, :text
      add :epg_channel_id, :string
      add :tv_archive, :boolean, default: false
      add :tv_archive_duration, :integer
      add :direct_source, :text
      add :dead_since, :utc_datetime
      add :provider_id, references(:providers, on_delete: :delete_all), null: false

      # Composite: an item and its catalog row always belong to the same provider.
      add :catalog_item_id,
          references(:catalog_items,
            with: [provider_id: :provider_id],
            name: :live_channels_catalog_item_provider_fk,
            on_delete: :delete_all
          ),
          null: false

      timestamps(type: :utc_datetime)
    end

    create index(:live_channels, [:provider_id])
    create unique_index(:live_channels, [:provider_id, :stream_id])
    create index(:live_channels, [:provider_id, :name])
    create index(:live_channels, [:dead_since], where: "dead_since IS NOT NULL")

    create index(:live_channels, ["name gin_trgm_ops"],
             using: :gin,
             name: :live_channels_name_trgm_idx
           )

    create unique_index(:live_channels, [:catalog_item_id])
    create index(:live_channels, [:catalog_item_id, :provider_id])
  end
end
