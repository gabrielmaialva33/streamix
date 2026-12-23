defmodule Streamix.Workers.SyncAnimezeyProviderWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :animezey_sync,
    max_attempts: 3,
    unique: [period: 30, fields: [:worker, :args], states: :incomplete]

  require Logger

  import Ecto.Query

  alias Streamix.Animezey
  alias Streamix.{Providers, Repo, SafeLog}

  @slice_requests 1_000
  @slice_deadline_ms :timer.minutes(50)
  @upstream_retry_seconds 300
  @session_retry_seconds 3_600
  @worker_name "Streamix.Workers.SyncAnimezeyProviderWorker"

  @impl Oban.Worker
  def timeout(_job), do: :timer.hours(1)

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, args: args}) do
    if Animezey.enabled?() do
      with {:ok, provider} <- ensure_provider(),
           {:ok, provider} <- fetch_provider(provider.id) do
        dispatch(provider, args["cursor"], job_id)
      end
    else
      :ok
    end
  end

  defp dispatch(provider, nil, job_id) do
    if continuation_exists?(provider.id, job_id), do: :ok, else: run_sync(provider, nil)
  end

  defp dispatch(provider, cursor, _job_id), do: run_sync(provider, cursor)

  defp run_sync(provider, cursor) do
    started_at = System.monotonic_time(:millisecond)

    result =
      Animezey.run_with_request_budget(
        @slice_requests,
        fn ->
          Animezey.sync_provider(provider, cursor: cursor)
        end,
        deadline_ms: @slice_deadline_ms
      )

    :telemetry.execute(
      [:streamix, :animezey, :sync, :stop],
      %{duration_ms: System.monotonic_time(:millisecond) - started_at},
      %{provider_id: provider.id, status: result_status(result)}
    )

    case result do
      {:ok, stats} ->
        Providers.mark_animezey_healthy()

        Logger.info(
          "[Animezey] catalog sync completed: #{stats.movies_count} movies and " <>
            "#{stats.series_count} series read, #{stats.unchanged_count} unchanged, " <>
            "#{stats.failed_count} skipped"
        )

        :ok

      {:pause, next_cursor, :session_required} ->
        Providers.mark_animezey_degraded(:session_required)
        Logger.warning("[Animezey] sync paused until a new session cookie is injected")
        schedule_continuation(provider.id, next_cursor, :session_required)

      {:pause, next_cursor, {:slice_exhausted, _count} = reason} ->
        # A full slice of answered requests proves the session works again.
        Providers.mark_animezey_healthy()
        schedule_continuation(provider.id, next_cursor, reason)

      {:pause, next_cursor, reason} ->
        schedule_continuation(provider.id, next_cursor, reason)

      {:error, reason} = error ->
        Providers.update_animezey_sync(provider.id, %{sync_status: "failed"})
        Logger.error("[Animezey] catalog sync failed", reason: SafeLog.redact_inspect(reason))
        error
    end
  end

  defp continuation_exists?(provider_id, job_id) do
    provider_id = Integer.to_string(provider_id)
    job_id = job_id || 0

    from(job in Oban.Job,
      where: job.worker == ^@worker_name,
      where: job.state in ~w(available scheduled executing retryable),
      where: job.id != ^job_id,
      where: fragment("?->>'provider_id' = ?", job.args, ^provider_id),
      select: true,
      limit: 1
    )
    |> Repo.one()
    |> Kernel.==(true)
  end

  defp result_status({:ok, _stats}), do: :completed
  defp result_status({:pause, _cursor, :session_required}), do: :session_required
  defp result_status({:pause, _cursor, _reason}), do: :paused
  defp result_status({:error, _reason}), do: :failed

  defp ensure_provider do
    case Providers.ensure_animezey_provider() do
      {:ok, %{id: _id} = provider} -> {:ok, provider}
      {:ok, :disabled} -> {:error, :disabled}
      {:error, _reason} = error -> error
    end
  end

  defp fetch_provider(id) do
    case Providers.get_provider(id) do
      %{provider_type: :animezey} = provider -> {:ok, provider}
      _other -> {:error, :animezey_provider_not_found}
    end
  end

  defp schedule_continuation(provider_id, cursor, reason) do
    delay = continuation_delay(reason)

    case %{"provider_id" => provider_id, "cursor" => cursor}
         |> __MODULE__.new(
           schedule_in: delay,
           unique: [states: [:available, :scheduled, :retryable, :suspended]]
         )
         |> Oban.insert() do
      {:ok, _job} ->
        Providers.update_animezey_sync(provider_id, %{sync_status: pause_status(reason)})
        {:ok, :continued}

      {:error, reason} = error ->
        Logger.error("[Animezey] sync continuation enqueue failed",
          reason: SafeLog.redact_inspect(reason)
        )

        error
    end
  end

  defp continuation_delay({:slice_exhausted, _count}), do: 5
  defp continuation_delay({:quota_exhausted, _count}), do: Animezey.seconds_until_quota_reset()
  defp continuation_delay({:rate_limited, _status, retry_after}), do: retry_after
  defp continuation_delay({:upstream_unavailable, _reason}), do: @upstream_retry_seconds
  # Costs no upstream request: without credentials the client answers locally.
  defp continuation_delay(:session_required), do: @session_retry_seconds

  defp pause_status({:quota_exhausted, _count}), do: "paused_quota"
  defp pause_status(:session_required), do: "session_required"
  defp pause_status(_reason), do: "paused_upstream"
end
