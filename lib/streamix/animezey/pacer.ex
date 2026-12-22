defmodule Streamix.Animezey.Pacer do
  @moduledoc false

  # One slot per window is shared by the sync, which always has a next request
  # ready, and by a viewer pressing play, who can only wait two seconds. Racing
  # them for the slot made playback lose. A waiting playback request therefore
  # announces itself in the registry and background callers leave the next slot
  # alone; the total request rate does not change. The registry drops the entry
  # when its process dies, so a crashed viewer never blocks the sync.

  require Logger

  @window_ms 1_000
  @max_wait_ms 60_000
  @jitter_ms 150
  @yield_ms 50
  @registry Streamix.StreamRegistry
  @playback_waiting {__MODULE__, :playback_waiting}

  @spec acquire(non_neg_integer()) :: :ok | {:error, :timeout}
  def acquire(max_wait_ms \\ @max_wait_ms), do: acquire(:api, max_wait_ms)

  @spec acquire(:api | :tmdb, non_neg_integer()) :: :ok | {:error, :timeout}
  def acquire(bucket, max_wait_ms) when bucket in [:api, :tmdb] and is_integer(max_wait_ms) do
    do_acquire(bucket, :background, System.monotonic_time(:millisecond), max_wait_ms)
  end

  @doc "Takes the next `:api` slot ahead of any background caller."
  @spec acquire_playback(non_neg_integer()) :: :ok | {:error, :timeout}
  def acquire_playback(max_wait_ms) when is_integer(max_wait_ms) do
    do_acquire(:api, :playback, System.monotonic_time(:millisecond), max_wait_ms)
  after
    Registry.unregister(@registry, @playback_waiting)
  end

  defp do_acquire(bucket, workload, started_at, max_wait_ms) do
    case take_slot(bucket, workload) do
      :ok ->
        :ok

      {:wait, wait_ms} ->
        elapsed = System.monotonic_time(:millisecond) - started_at

        if elapsed + wait_ms > max_wait_ms do
          Logger.warning("[Animezey] pacing deadline exhausted")
          {:error, :timeout}
        else
          Process.sleep(wait_ms + :rand.uniform(@jitter_ms))
          do_acquire(bucket, workload, started_at, max_wait_ms)
        end
    end
  end

  defp take_slot(:api, :background) do
    if playback_waiting?(), do: {:wait, @yield_ms}, else: hit(:api)
  end

  defp take_slot(:api, :playback) do
    # Repeated on every attempt: another viewer may have held the entry before.
    _ = Registry.register(@registry, @playback_waiting, nil)
    hit(:api)
  end

  defp take_slot(bucket, _workload), do: hit(bucket)

  defp playback_waiting?, do: Registry.lookup(@registry, @playback_waiting) != []

  defp hit(bucket) do
    case Streamix.RateLimit.hit("animezey:#{bucket}", @window_ms, limit(bucket)) do
      {:allow, _count} ->
        :ok

      {:deny, ms_until_next_window} ->
        {:wait, ms_until_next_window}
    end
  end

  def limit(bucket \\ :api) do
    key = if bucket == :tmdb, do: :tmdb_requests_per_second, else: :requests_per_second
    default = if bucket == :tmdb, do: 10, else: 1

    Application.get_env(:streamix, __MODULE__, [])
    |> Keyword.get(key, default)
  end
end
