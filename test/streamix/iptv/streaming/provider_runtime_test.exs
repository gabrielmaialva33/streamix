defmodule Streamix.Iptv.Streaming.ProviderRuntimeTest do
  use ExUnit.Case, async: false

  alias Streamix.Iptv.ProviderCapabilities
  alias Streamix.Iptv.Streaming.ProviderRuntime

  setup do
    ProviderRuntime.reset()
    on_exit(&ProviderRuntime.reset/0)
  end

  test "budgets live leases against the account max_connections" do
    provider_id = 101
    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 2))

    assert {:ok, first} = ProviderRuntime.acquire(provider_id, :live)
    assert {:ok, second} = ProviderRuntime.acquire(provider_id, :live)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :live)

    assert %{capacity: %{available: 0, leased_connections: 2}} =
             ProviderRuntime.snapshot(provider_id)

    assert :ok = ProviderRuntime.release(first)

    assert %{capacity: %{available: 1, leased_connections: 1}} =
             ProviderRuntime.snapshot(provider_id)

    ProviderRuntime.release(second)
  end

  test "an operator ceiling overrides an under-reported account max_connections" do
    provider_id = 107
    # Providers routinely advertise 1 while happily serving several streams.
    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 1))

    assert {:ok, only} = ProviderRuntime.acquire(provider_id, :live)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :live)
    ProviderRuntime.release(only)

    previous = Application.get_env(:streamix, :live_connection_ceiling)
    Application.put_env(:streamix, :live_connection_ceiling, 3)
    on_exit(fn -> restore_live_ceiling(previous) end)

    leases = acquire_leases(provider_id, :live, 3)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :live)

    assert %{capacity: %{max_connections: 3}} = ProviderRuntime.snapshot(provider_id)

    Enum.each(leases, &ProviderRuntime.release/1)
  end

  test "falls back to the reported max_connections when no ceiling is configured" do
    provider_id = 108
    previous = Application.get_env(:streamix, :live_connection_ceiling)
    Application.delete_env(:streamix, :live_connection_ceiling)
    on_exit(fn -> restore_live_ceiling(previous) end)

    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 2))

    assert %{capacity: %{max_connections: 2}} = ProviderRuntime.snapshot(provider_id)
  end

  test "allows VOD leases up to the configured ceiling above max_connections" do
    provider_id = 106
    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 2))

    leases = acquire_leases(provider_id, :vod, 4)

    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :vod)
    Enum.each(leases, &ProviderRuntime.release/1)
  end

  test "reserves observed external connections without double counting owned leases" do
    provider_id = 102

    ProviderRuntime.put_capabilities(
      provider_id,
      capabilities(max_connections: 2, active_connections: 1)
    )

    assert {:ok, lease} = ProviderRuntime.acquire(provider_id, :live)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :live)

    assert %{
             capacity: %{
               observed_active_connections: 1,
               external_active_connections: 1,
               leased_connections: 1
             }
           } =
             ProviderRuntime.snapshot(provider_id)

    ProviderRuntime.release(lease)
  end

  test "subtracts owned leases from a fresh upstream active connection sample" do
    provider_id = 105

    assert {:ok, first_lease} = ProviderRuntime.acquire(provider_id, :live)

    ProviderRuntime.put_capabilities(
      provider_id,
      capabilities(max_connections: 2, active_connections: 1)
    )

    assert %{capacity: %{external_active_connections: 0, available: 1}} =
             ProviderRuntime.snapshot(provider_id)

    assert {:ok, second_lease} = ProviderRuntime.acquire(provider_id, :live)
    ProviderRuntime.release(first_lease)
    ProviderRuntime.release(second_lease)
  end

  test "automatically releases leases when their owner exits" do
    provider_id = 103
    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 1))

    owner =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    owner_monitor = Process.monitor(owner)

    assert {:ok, _lease} = ProviderRuntime.acquire(provider_id, :live, owner)
    assert %{capacity: %{available: 0}} = ProviderRuntime.snapshot(provider_id)

    Process.exit(owner, :kill)
    assert_receive {:DOWN, ^owner_monitor, :process, ^owner, :killed}

    assert_eventually_available(provider_id)
  end

  test "tracks control, live and VOD health independently" do
    provider_id = 104

    ProviderRuntime.record_success(provider_id, :control, 100)
    ProviderRuntime.record_success(provider_id, :control, 200)
    ProviderRuntime.record_failure(provider_id, :vod, {:unexpected_status, 503})

    snapshot = ProviderRuntime.snapshot(provider_id)

    assert snapshot.dimensions.control.status == :healthy
    assert_in_delta snapshot.dimensions.control.ewma_latency_ms, 130.0, 0.01
    assert snapshot.dimensions.live.status == :unknown
    assert snapshot.dimensions.vod.status == :degraded
    assert snapshot.dimensions.vod.last_error == %{kind: :http_status, status: 503}

    ProviderRuntime.record_failure(provider_id, :vod, :timeout)
    ProviderRuntime.record_failure(provider_id, :vod, :timeout)

    assert ProviderRuntime.snapshot(provider_id).dimensions.vod.status == :unhealthy
  end

  test "account_connection_limit caps both live and VOD leases" do
    provider_id = 109
    previous_acl = Application.get_env(:streamix, :account_connection_limit)
    previous_vod = Application.get_env(:streamix, :vod_connection_ceiling)
    Application.put_env(:streamix, :account_connection_limit, 2)
    Application.put_env(:streamix, :vod_connection_ceiling, 10)

    on_exit(fn ->
      restore_env(:account_connection_limit, previous_acl)
      restore_env(:vod_connection_ceiling, previous_vod)
    end)

    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 5))

    live_lease = acquire_leases(provider_id, :live, 1)
    vod_lease = acquire_leases(provider_id, :vod, 1)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :live)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :vod)

    assert %{capacity: %{account_limit: 2, leased_connections: 2}} =
             ProviderRuntime.snapshot(provider_id)

    Enum.each(live_lease ++ vod_lease, &ProviderRuntime.release/1)
  end

  test "a source without an account ignores account_connection_limit but keeps its ceiling" do
    provider_id = 111
    previous_acl = Application.get_env(:streamix, :account_connection_limit)
    previous_vod = Application.get_env(:streamix, :vod_connection_ceiling)
    Application.put_env(:streamix, :account_connection_limit, 2)
    Application.put_env(:streamix, :vod_connection_ceiling, 5)

    on_exit(fn ->
      restore_env(:account_connection_limit, previous_acl)
      restore_env(:vod_connection_ceiling, previous_vod)
    end)

    acquire = fn ->
      ProviderRuntime.acquire(provider_id, :vod, self(), account_limited?: false)
    end

    leases = for _index <- 1..5, do: elem({:ok, _lease} = acquire.(), 1)
    assert {:error, :capacity_exhausted} = acquire.()

    assert %{capacity: %{account_limit: nil, available: 0, leased_connections: 5}} =
             ProviderRuntime.snapshot(provider_id)

    Enum.each(leases, &ProviderRuntime.release/1)
  end

  test "without account_connection_limit, dimension ceilings apply independently" do
    provider_id = 110
    previous = Application.get_env(:streamix, :account_connection_limit)
    Application.delete_env(:streamix, :account_connection_limit)
    on_exit(fn -> restore_env(:account_connection_limit, previous) end)

    ProviderRuntime.put_capabilities(provider_id, capabilities(max_connections: 2))

    leases = acquire_leases(provider_id, :vod, 4)
    assert {:error, :capacity_exhausted} = ProviderRuntime.acquire(provider_id, :vod)

    assert %{capacity: %{account_limit: nil}} = ProviderRuntime.snapshot(provider_id)

    Enum.each(leases, &ProviderRuntime.release/1)
  end

  defp restore_env(key, nil), do: Application.delete_env(:streamix, key)
  defp restore_env(key, value), do: Application.put_env(:streamix, key, value)

  defp capabilities(overrides) do
    struct!(ProviderCapabilities, [authenticated?: true, active?: true] ++ overrides)
  end

  defp restore_live_ceiling(nil), do: Application.delete_env(:streamix, :live_connection_ceiling)

  defp restore_live_ceiling(value),
    do: Application.put_env(:streamix, :live_connection_ceiling, value)

  defp acquire_leases(provider_id, traffic_class, count) do
    for _index <- 1..count do
      assert {:ok, lease} = ProviderRuntime.acquire(provider_id, traffic_class)
      lease
    end
  end

  defp assert_eventually_available(provider_id, attempts \\ 20)

  defp assert_eventually_available(provider_id, 0) do
    assert %{capacity: %{available: 1, leased_connections: 0}} =
             ProviderRuntime.snapshot(provider_id)
  end

  defp assert_eventually_available(provider_id, attempts) do
    case ProviderRuntime.snapshot(provider_id) do
      %{capacity: %{available: 1, leased_connections: 0}} ->
        :ok

      _ ->
        receive do
        after
          1 -> assert_eventually_available(provider_id, attempts - 1)
        end
    end
  end
end
