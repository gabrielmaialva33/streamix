defmodule Streamix.Repo.Migrations.SeedEmbedProviders do
  use Ecto.Migration

  # The public iframe players are catalog-less system providers. See
  # docs/embed-iframe-playback.md.
  def up do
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
    execute("DELETE FROM providers WHERE provider_type = 'embed' AND is_system = true")
  end
end
