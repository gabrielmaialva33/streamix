defmodule Streamix.Repo.Migrations.AddEmbedProviderType do
  use Ecto.Migration

  # migration-safety: reviewed — the provider_type check is dropped and immediately
  # recreated as a strict superset in the same transaction. The new partial unique
  # index only covers the two new catalog-less system rows. Rollback refuses to
  # narrow the enum while embed rows exist instead of deleting provider data.
  def up do
    drop constraint(:providers, :providers_provider_type_check)

    create constraint(:providers, :providers_provider_type_check,
             check: "provider_type IN ('xtream', 'animezey', 'torrent', 'embedplay', 'embed')"
           )

    create unique_index(:providers, [:url],
             where: "provider_type = 'embed' AND is_system = true",
             name: :providers_embed_system_url_unique
           )

    execute("""
    INSERT INTO providers
      (name, url, provider_type, is_system, visibility, is_active, server_info, inserted_at, updated_at)
    VALUES
      ('BingeAPI', 'https://bingeapi.st', 'embed', true, 'global', true,
       '{"slug":"bingeapi"}', NOW(), NOW()),
      ('Viduki', 'https://www.viduki.net', 'embed', true, 'global', true,
       '{"slug":"viduki"}', NOW(), NOW())
    ON CONFLICT DO NOTHING
    """)
  end

  def down do
    %{rows: [[embed_count]]} =
      repo().query!("SELECT count(*) FROM providers WHERE provider_type = 'embed'")

    if embed_count > 0 do
      raise """
      Refusing to roll back: #{embed_count} embed provider(s) still exist.
      Remove or migrate those providers deliberately first; this migration never
      deletes provider or catalog rows on your behalf.
      """
    end

    drop index(:providers, [:url], name: :providers_embed_system_url_unique)
    drop constraint(:providers, :providers_provider_type_check)

    create constraint(:providers, :providers_provider_type_check,
             check: "provider_type IN ('xtream', 'animezey', 'torrent', 'embedplay')"
           )
  end
end
