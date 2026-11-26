defmodule Streamix.Iptv.Content.CardSnapshotCache do
  @moduledoc """
  Bounded, node-local storage of canonical ID tuples (never catalog records).
  Entries expire after 30 seconds; at most 32 snapshots and 32 MiB of terms
  are retained. Oversized snapshots are served without caching. Cache loss
  only costs a rebuild; authorization is always performed by the caller.
  """
  use GenServer

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def get(key, server \\ __MODULE__), do: GenServer.call(server, {:get, key})
  def put(key, ids, server \\ __MODULE__), do: GenServer.call(server, {:put, key, ids})

  @impl true
  def init(opts),
    do:
      {:ok,
       %{
         entries: %{},
         bytes: 0,
         limit: Keyword.get(opts, :limit, 32),
         max_bytes: Keyword.get(opts, :max_bytes, 32 * 1024 * 1024),
         ttl: Keyword.get(opts, :ttl, 30_000),
         serial: 0
       }}

  @impl true
  def handle_call({:get, key}, _from, state) do
    state = expire(state)

    result =
      case state.entries[key] do
        nil -> :miss
        entry -> {:ok, entry.ids}
      end

    {:reply, result, state}
  end

  def handle_call({:put, key, ids}, _from, state) do
    state = state |> expire() |> remove(key)
    # ID tuples contain only small integers. Flat size counts the retained
    # BEAM words rather than the much smaller serialized representation.
    bytes = :erts_debug.flat_size(ids) * :erlang.system_info(:wordsize)

    state =
      if bytes <= state.max_bytes do
        state = make_room(state, bytes)
        entry = %{ids: ids, bytes: bytes, expires: now() + state.ttl, serial: state.serial}

        %{
          state
          | entries: Map.put(state.entries, key, entry),
            bytes: state.bytes + bytes,
            serial: state.serial + 1
        }
      else
        state
      end

    {:reply, :ok, state}
  end

  defp make_room(state, bytes)
       when map_size(state.entries) < state.limit and state.bytes + bytes <= state.max_bytes,
       do: state

  defp make_room(state, bytes) do
    {key, _entry} = Enum.min_by(state.entries, fn {_key, entry} -> entry.serial end)
    state |> remove(key) |> make_room(bytes)
  end

  defp expire(state) do
    now = now()

    Enum.reduce(state.entries, state, fn {key, entry}, acc ->
      if entry.expires <= now, do: remove(acc, key), else: acc
    end)
  end

  defp remove(state, key) do
    case Map.pop(state.entries, key) do
      {nil, _} -> state
      {entry, entries} -> %{state | entries: entries, bytes: state.bytes - entry.bytes}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
