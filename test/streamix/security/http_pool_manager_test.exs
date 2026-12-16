defmodule Streamix.Security.HttpPoolManagerTest do
  use ExUnit.Case, async: false
  alias Streamix.Security.{HttpPoolManager, UrlValidator}

  setup do
    start_supervised!({Finch, name: __MODULE__.Finch})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: __MODULE__.Pools})

    manager =
      start_supervised!(
        {HttpPoolManager,
         name: __MODULE__.Manager, finch: __MODULE__.Finch, supervisor: __MODULE__.Pools, limit: 1}
      )

    {:ok, target} = UrlValidator.authorize_url("http://93.184.216.34/fixture")
    %{manager: manager, target: target}
  end

  test "active pools cannot be evicted and public/private leases never share", %{
    manager: manager,
    target: target
  } do
    assert {:ok, first, _, key} = HttpPoolManager.checkout(target, manager)
    assert {:ok, second, _, ^key} = HttpPoolManager.checkout(target, manager)
    private = %{target | policy: :private}
    assert {:error, :upstream_pool_busy} = HttpPoolManager.checkout(private, manager)
    HttpPoolManager.release(first, manager)
    assert {:error, :upstream_pool_busy} = HttpPoolManager.checkout(private, manager)
    HttpPoolManager.release(second, manager)
    assert {:ok, third, _, other_key} = HttpPoolManager.checkout(private, manager)
    refute key == other_key
    assert DynamicSupervisor.count_children(__MODULE__.Pools).active == 1
    HttpPoolManager.release(third, manager)
  end

  test "expired authorization creates no pool", %{manager: manager, target: target} do
    target = %{target | expires_at: System.monotonic_time(:millisecond) - 1}
    assert {:error, :destination_expired} = HttpPoolManager.checkout(target, manager)
    assert DynamicSupervisor.count_children(__MODULE__.Pools).active == 0
  end
end
