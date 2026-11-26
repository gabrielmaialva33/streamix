defmodule Streamix.Iptv.Content.CardSnapshotCacheTest do
  use ExUnit.Case, async: true
  alias Streamix.Iptv.Content.CardSnapshotCache

  test "entry and byte bounds evict oldest IDs, never retain oversized snapshots" do
    cache = start_supervised!({CardSnapshotCache, name: nil, limit: 2, max_bytes: 128})
    assert :ok = CardSnapshotCache.put(:a, {1, 2}, cache)
    assert :ok = CardSnapshotCache.put(:b, {3, 4}, cache)
    assert {:ok, {1, 2}} = CardSnapshotCache.get(:a, cache)
    assert :ok = CardSnapshotCache.put(:c, {5}, cache)
    assert :miss = CardSnapshotCache.get(:a, cache)
    assert {:ok, {3, 4}} = CardSnapshotCache.get(:b, cache)
    assert :ok = CardSnapshotCache.put(:large, List.to_tuple(Enum.to_list(1..100)), cache)
    assert :miss = CardSnapshotCache.get(:large, cache)
    assert :sys.get_state(cache).bytes <= 128
  end

  test "absolute expiration does not renew on reads" do
    cache = start_supervised!({CardSnapshotCache, name: nil})
    CardSnapshotCache.put(:a, {1}, cache)
    assert {:ok, {1}} = CardSnapshotCache.get(:a, cache)

    :sys.replace_state(cache, fn state ->
      put_in(state.entries.a.expires, System.monotonic_time(:millisecond) - 1)
    end)

    assert :miss = CardSnapshotCache.get(:a, cache)
    assert :sys.get_state(cache).bytes == 0
  end
end
