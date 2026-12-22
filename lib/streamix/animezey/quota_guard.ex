defmodule Streamix.Animezey.QuotaGuard do
  @moduledoc false

  @default_daily_limit 8_000
  @default_playback_reserve 1_000
  @key_prefix "animezey:quota:"
  @key_ttl 36 * 60 * 60
  @reset_buffer_seconds 5

  @consume_script """
  local current = tonumber(redis.call("GET", KEYS[1]) or "0")
  local limit = tonumber(ARGV[1])
  if current >= limit then
    return {current, 0}
  end
  local count = redis.call("INCR", KEYS[1])
  redis.call("EXPIRE", KEYS[1], tonumber(ARGV[2]))
  return {count, 1}
  """

  @type workload :: :background | :playback

  @spec consume(workload()) ::
          {:ok, :ok | :warning, non_neg_integer()}
          | {:error, :exhausted, non_neg_integer()}
  def consume(workload \\ :background) when workload in [:background, :playback] do
    policy = policy()
    limit = if workload == :playback, do: policy.daily_limit, else: policy.background_limit

    case Redix.command(:streamix_redis, [
           "EVAL",
           @consume_script,
           "1",
           key_for_today(),
           Integer.to_string(limit),
           Integer.to_string(@key_ttl)
         ]) do
      {:ok, [count, 1]} when is_integer(count) -> {:ok, :ok, count}
      {:ok, [count, 0]} when is_integer(count) -> {:error, :exhausted, count}
      _other -> {:ok, :ok, 0}
    end
  rescue
    _error -> {:ok, :ok, 0}
  end

  def policy do
    config = Application.get_env(:streamix, __MODULE__, [])
    daily_limit = Keyword.get(config, :daily_limit, @default_daily_limit)
    playback_reserve = Keyword.get(config, :playback_reserve, @default_playback_reserve)

    if not is_integer(daily_limit) or daily_limit < 1 do
      raise ArgumentError, "Animezey daily_limit must be a positive integer"
    end

    if not is_integer(playback_reserve) or playback_reserve < 0 or
         playback_reserve >= daily_limit do
      raise ArgumentError,
            "Animezey playback_reserve must be a non-negative integer below daily_limit"
    end

    %{
      daily_limit: daily_limit,
      background_limit: daily_limit - playback_reserve,
      playback_reserve: playback_reserve
    }
  end

  def seconds_until_reset(now \\ DateTime.utc_now()) do
    next_date = now |> DateTime.to_date() |> Date.add(1)
    {:ok, next_midnight} = DateTime.new(next_date, ~T[00:00:00], "Etc/UTC")
    max(1, DateTime.diff(next_midnight, now, :second) + @reset_buffer_seconds)
  end

  def reset_today do
    case Redix.command(:streamix_redis, ["DEL", key_for_today()]) do
      {:ok, _value} -> :ok
      error -> error
    end
  end

  def current_count do
    case Redix.command(:streamix_redis, ["GET", key_for_today()]) do
      {:ok, nil} -> 0
      {:ok, value} when is_binary(value) -> String.to_integer(value)
      _other -> 0
    end
  rescue
    _error -> 0
  end

  def status do
    policy = policy()
    count = current_count()

    %{
      count: count,
      limit: policy.daily_limit,
      remaining: max(0, policy.daily_limit - count),
      background_remaining: max(0, policy.background_limit - count),
      playback_reserve: policy.playback_reserve
    }
  end

  defp key_for_today do
    @key_prefix <> (DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601())
  end
end
