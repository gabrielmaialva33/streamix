defmodule Streamix.Workers.SyncAllProvidersWorker do
  @moduledoc """
  Periodic worker that triggers sync for personal Xtream providers only.
  Runs via Oban Cron plugin every 6 hours.

  The system/global Xtream provider is owned exclusively by
  `SyncGlobalProviderWorker`. Keeping it out of this dispatcher prevents
  overlapping syncs against the same provider and catalog rows.

  Animezey has its own dispatcher (`SyncAnimezeyProviderWorker`) that fans
  out to per-root `ScanRootWorker`s with bounded timeouts. Torrent
  aggregators are credential-less and run through
  `SyncTorrentProviderWorker`. Both would crash here:
  `XtreamClient.build_url/5` calls `URI.encode_www_form(nil)` on a
  torrent provider's empty username/password and FunctionClauseErrors
  the whole job. The previous `!= :gindex` filter accidentally pulled
  torrent rows in; matching on `== :xtream` keeps the worker honest.

  Uses `:enqueue` strategy for series details, which queues background
  jobs to sync seasons/episodes in batches (50 series per batch by
  default).
  """

  use Oban.Worker, queue: :sync, max_attempts: 1

  alias Streamix.Providers
  alias Streamix.Workers.SyncProviderWorker

  require Logger

  @impl Oban.Worker
  def perform(_job) do
    Logger.info("Starting periodic sync for all providers")

    providers = Providers.list_personal_xtream_providers()

    count = length(providers)

    Logger.info("Found #{count} xtream providers to sync")

    # Skip series details — they're synced on-demand when a user opens a
    # series. Stagger enqueues by 30s so the sync queue isn't burst-loaded
    # with N jobs the moment the cron fires; with concurrency 3 a burst
    # leaves the rest sitting in queue while the upstream gets hammered.
    providers
    |> Enum.with_index()
    |> Enum.each(fn {provider, idx} ->
      SyncProviderWorker.enqueue(provider,
        series_details: :skip,
        schedule_in: idx * 30
      )
    end)

    Logger.info("Enqueued sync jobs for #{count} providers (staggered every 30s)")

    :ok
  end
end
