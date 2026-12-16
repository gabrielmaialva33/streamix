defmodule Streamix.Iptv.Content.VisibleCardSnapshotTest do
  use ExUnit.Case, async: true
  alias Streamix.Iptv.Content.VisibleCardSnapshot

  test "tuple pages support first, deep, partial, empty and zero-sized slices" do
    ids = List.to_tuple(Enum.to_list(1..100_000))
    assert VisibleCardSnapshot.slice(ids, 0, 3) == [1, 2, 3]
    assert VisibleCardSnapshot.slice(ids, 99_998, 20) == [99_999, 100_000]
    assert VisibleCardSnapshot.slice(ids, 100_000, 20) == []
    assert VisibleCardSnapshot.slice(ids, 0, 0) == []
    assert VisibleCardSnapshot.slice({}, 0, 20) == []
  end
end
