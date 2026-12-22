defmodule Streamix.Animezey.Pacer do
  @moduledoc false

  require Logger

  @window_ms 1_000
  @max_wait_ms 60_000
  @jitter_ms 150

  @spec acquire(non_neg_integer()) :: :ok | {:error, :timeout}
  def acquire(max_wait_ms \\ @max_wait_ms), do: acquire(:api, max_wait_ms)

  @spec acquire(:api | :tmdb, non_neg_integer()) :: :ok | {:error, :timeout}
  def acquire(bucket, max_wait_ms) when bucket in [:api, :tmdb] and is_integer(max_wait_ms) do
    do_acquire(bucket, System.monotonic_time(:millisecond), max_wait_ms)
  end

  defp do_acquire(bucket, started_at, max_wait_ms) do
    case Streamix.RateLimit.hit("animezey:#{bucket}", @window_ms, limit(bucket)) do
      {:allow, _count} ->
        :ok

      {:deny, ms_until_next_window} ->
        elapsed = System.monotonic_time(:millisecond) - started_at

        if elapsed + ms_until_next_window > max_wait_ms do
          Logger.warning("[Animezey] pacing deadline exhausted")
          {:error, :timeout}
        else
          Process.sleep(ms_until_next_window + :rand.uniform(@jitter_ms))
          do_acquire(bucket, started_at, max_wait_ms)
        end
    end
  end

  def limit(bucket \\ :api) do
    key = if bucket == :tmdb, do: :tmdb_requests_per_second, else: :requests_per_second
    default = if bucket == :tmdb, do: 10, else: 1

    Application.get_env(:streamix, __MODULE__, [])
    |> Keyword.get(key, default)
  end
end
