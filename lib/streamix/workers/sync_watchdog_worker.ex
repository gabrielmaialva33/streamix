defmodule Streamix.Workers.SyncWatchdogWorker do
  @moduledoc """
  Reconciles `providers.sync_status` with the actual Oban job table.

  A provider can get stuck in `sync_status="syncing"` when its worker disappears
  during a deploy or is cancelled manually. The watchdog resets stale runs with
  no in-flight related job to `failed`; scheduled Animezey continuations count
  as in-flight work and are left untouched.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query

  alias Streamix.{Providers, Repo}

  require Logger

  @xtream_worker "Streamix.Workers.SyncProviderWorker"
  @animezey_worker "Streamix.Workers.SyncAnimezeyProviderWorker"

  @torrent_workers [
    "Streamix.Workers.SyncTorrentProviderWorker",
    "Streamix.Workers.Torrent.SyncSourceWorker",
    "Streamix.Workers.Torrent.SyncOrchestratorWorker"
  ]

  @in_flight_states ~w(available scheduled executing retryable)
  @stuck_threshold_minutes 60

  @impl Oban.Worker
  def perform(_job) do
    threshold =
      DateTime.utc_now()
      |> DateTime.add(-@stuck_threshold_minutes, :minute)
      |> DateTime.truncate(:second)
      |> DateTime.to_naive()

    threshold
    |> Providers.list_stale_sync_candidates()
    |> Enum.each(&maybe_reset/1)

    :ok
  end

  defp maybe_reset(provider) do
    workers = workers_for(provider)

    in_flight =
      from(j in Oban.Job,
        where: j.worker in ^workers,
        where: j.state in ^@in_flight_states,
        where: fragment("(?->>'provider_id')::int = ?", j.args, ^provider.id),
        select: count(j.id)
      )
      |> Repo.one()

    if in_flight == 0 do
      Logger.warning(
        "[SyncWatchdog] provider #{provider.id} (#{provider.name}) stuck in syncing " <>
          ">#{@stuck_threshold_minutes}m with no in-flight jobs — resetting to failed"
      )

      Providers.update_provider(provider, %{sync_status: "failed"})
    else
      Logger.debug(
        "[SyncWatchdog] provider #{provider.id} still has #{in_flight} in-flight jobs, leaving syncing"
      )

      :ok
    end
  end

  defp workers_for(%{provider_type: :animezey}), do: [@animezey_worker]
  defp workers_for(%{provider_type: :torrent}), do: @torrent_workers
  defp workers_for(_provider), do: [@xtream_worker]
end
