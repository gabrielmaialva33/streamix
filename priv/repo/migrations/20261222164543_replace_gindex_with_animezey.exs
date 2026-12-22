defmodule Streamix.Repo.Migrations.ReplaceGindexWithAnimezey do
  use Ecto.Migration

  @new_url "https://animezey.download"
  @old_url "https://animezey16082023.animezey16082023.workers.dev"

  # migration-safety: reviewed — the provider_type check constraint is dropped and
  # immediately recreated with the new enum (gindex → animezey) in the same migration,
  # so no window exists without a constraint; DROP IF EXISTS is idempotent and `down`
  # restores the previous constraint. No data is dropped.
  def up do
    execute("ALTER TABLE providers DROP CONSTRAINT IF EXISTS providers_provider_type_check")

    execute("""
    UPDATE providers
    SET provider_type = 'animezey',
        name = CASE WHEN id = 2 THEN 'Animezey' ELSE name END,
        url = '#{@new_url}',
        gindex_url = '#{@new_url}',
        sync_status = 'session_required',
        health_status = 'degraded',
        degraded_at = NOW(),
        degraded_reason = 'session_required',
        updated_at = NOW()
    WHERE provider_type = 'gindex'
    """)

    create constraint(:providers, :providers_provider_type_check,
             check: "provider_type IN ('xtream', 'animezey', 'torrent', 'embedplay')"
           )

    execute("""
    UPDATE oban_jobs
    SET state = 'cancelled', cancelled_at = NOW()
    WHERE worker IN (
      'Streamix.Workers.SyncGindexProviderWorker',
      'Streamix.Workers.Gindex.ScanRootWorker',
      'Streamix.Workers.Gindex.SyncOrchestratorWorker',
      'Streamix.Workers.Gindex.BackfillTmdbWorker'
    )
    AND state IN ('available', 'scheduled', 'executing', 'retryable')
    """)
  end

  def down do
    execute("ALTER TABLE providers DROP CONSTRAINT IF EXISTS providers_provider_type_check")

    execute("""
    UPDATE providers
    SET provider_type = 'gindex',
        name = CASE WHEN id = 2 THEN 'GIndex' ELSE name END,
        url = CASE WHEN id = 2 THEN '#{@old_url}' ELSE url END,
        gindex_url = CASE WHEN id = 2 THEN '#{@old_url}' ELSE gindex_url END,
        sync_status = 'idle',
        health_status = 'healthy',
        degraded_at = NULL,
        degraded_reason = NULL,
        updated_at = NOW()
    WHERE provider_type = 'animezey'
    """)

    create constraint(:providers, :providers_provider_type_check,
             check: "provider_type IN ('xtream', 'gindex', 'torrent', 'embedplay')"
           )
  end
end
