defmodule Streamix.Security.HttpPoolManager do
  @moduledoc "Bounds pool cardinality, leases active requests and expires idle destinations."
  use GenServer

  @idle_ms 30_000
  @limit 64

  # Every viewer of one provider shares its destination, so a pool stays above
  # the per-provider HLS fetch lease cap (16) plus prefetches. Connections open
  # lazily: this is a ceiling, not a reservation.
  @pool_size 32
  @conn_idle_ms 30_000

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def checkout(target, server \\ __MODULE__), do: GenServer.call(server, {:checkout, target})
  def release(lease, server \\ __MODULE__), do: GenServer.call(server, {:release, lease})

  @impl true
  def init(opts) do
    {:ok,
     %{
       pools: %{},
       leases: %{},
       limit: Keyword.get(opts, :limit, @limit),
       finch: Keyword.get(opts, :finch, Streamix.PinnedFinch),
       supervisor: Keyword.get(opts, :supervisor, Streamix.PinnedPoolSupervisor),
       transport_opts: Keyword.get(opts, :transport_opts, [])
     }}
  end

  @impl true
  def handle_call({:checkout, target}, {owner, _}, state) do
    key = {target.scheme, target.host, target.port, target.ip, target.policy}

    with true <- target.expires_at > System.monotonic_time(:millisecond),
         {:ok, state} <- ensure_pool(state, key, target) do
      cancel_expiry(state.pools[key].timer)
      state = put_in(state.pools[key].timer, nil)
      lease = Process.monitor(owner)
      state = put_in(state.leases[lease], key)
      state = update_in(state.pools[key].users, &MapSet.put(&1, lease))
      {:reply, {:ok, lease, state.finch, key}, state}
    else
      false -> {:reply, {:error, :destination_expired}, state}
      {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
    end
  end

  def handle_call({:release, lease}, _from, state) do
    Process.demonitor(lease, [:flush])
    {:reply, :ok, drop_lease(state, lease)}
  end

  @impl true
  def handle_info({:DOWN, lease, :process, _pid, _reason}, state),
    do: handle_down(lease, state)

  def handle_info({:expire, key, generation}, state) do
    case state.pools[key] do
      %{generation: ^generation, users: users} ->
        {:noreply, if(MapSet.size(users) == 0, do: remove_pool(state, key), else: state)}

      _ ->
        {:noreply, state}
    end
  end

  defp handle_down(ref, state) do
    if Enum.any?(state.pools, fn {_, pool} -> pool.monitor == ref end),
      do: {:stop, :pool_terminated, state},
      else: {:noreply, drop_lease(state, ref)}
  end

  defp ensure_pool(state, key, target) do
    if Map.has_key?(state.pools, key) do
      {:ok, state}
    else
      state = make_room(state)

      if map_size(state.pools) < state.limit,
        do: start_pool(state, key, target),
        else: {:error, :upstream_pool_busy, state}
    end
  end

  defp make_room(state) when map_size(state.pools) < state.limit, do: state

  defp make_room(state) do
    state.pools
    |> Enum.filter(fn {_key, pool} -> MapSet.size(pool.users) == 0 end)
    |> Enum.min_by(fn {_, pool} -> pool.idle_at end, fn -> nil end)
    |> case do
      nil -> state
      {key, _} -> remove_pool(state, key)
    end
  end

  defp start_pool(state, key, target) do
    uri = %URI{scheme: target.scheme, host: to_string(:inet.ntoa(target.ip)), port: target.port}
    pool = Finch.Pool.new(URI.to_string(uri), tag: key)
    transport = Keyword.merge(state.transport_opts, timeout: 5_000, verify: :verify_peer)

    child =
      {Finch.Pool,
       finch: state.finch,
       pool: pool,
       size: @pool_size,
       count: 1,
       protocols: [:http1],
       conn_max_idle_time: @conn_idle_ms,
       conn_opts: [hostname: target.host, transport_opts: transport]}

    case DynamicSupervisor.start_child(state.supervisor, child) do
      {:ok, pid} ->
        entry = %{
          pid: pid,
          monitor: Process.monitor(pid),
          users: MapSet.new(),
          generation: nil,
          idle_at: 0,
          timer: nil
        }

        {:ok, put_in(state.pools[key], entry)}

      {:error, _} ->
        {:error, :upstream_pool_unavailable, state}
    end
  end

  defp drop_lease(state, lease) do
    case Map.pop(state.leases, lease) do
      {nil, _} ->
        state

      {key, leases} ->
        state = %{state | leases: leases}
        state = update_in(state.pools[key].users, &MapSet.delete(&1, lease))

        if MapSet.size(state.pools[key].users) == 0 do
          generation = make_ref()
          timer = Process.send_after(self(), {:expire, key, generation}, @idle_ms)

          state
          |> put_in([:pools, key, :timer], timer)
          |> put_in([:pools, key, :generation], generation)
          |> put_in([:pools, key, :idle_at], System.monotonic_time(:millisecond))
        else
          state
        end
    end
  end

  defp cancel_expiry(nil), do: :ok
  defp cancel_expiry(timer), do: Process.cancel_timer(timer)

  defp remove_pool(state, key) do
    cancel_expiry(state.pools[key].timer)
    Process.demonitor(state.pools[key].monitor, [:flush])
    DynamicSupervisor.terminate_child(state.supervisor, state.pools[key].pid)
    %{state | pools: Map.delete(state.pools, key)}
  end
end
