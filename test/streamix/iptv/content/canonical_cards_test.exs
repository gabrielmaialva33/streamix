defmodule Streamix.Iptv.Content.CanonicalCardsTest do
  use ExUnit.Case, async: true
  alias Streamix.Iptv.Content.CanonicalCards

  test "localized TMDB bridges are transitive regardless of input order" do
    rows = [row(1, "Alpha", "42"), row(2, "Beta"), row(3, "Beta", "42")]

    for permutation <- permutations(rows) do
      assert Enum.map(CanonicalCards.collapse(permutation), & &1.id) == [3]
    end
  end

  test "ambiguous unknown metadata cannot bridge different works" do
    rows = [row(1, "Thing", "1", 1982), row(2, "Thing", "2", 2011), row(3, "Thing")]

    for permutation <- permutations(rows) do
      assert ids(CanonicalCards.collapse(permutation)) == [1, 2, 3]
    end
  end

  test "known and missing years attach only to an unambiguous identity" do
    rows = [
      row(1, "Alpha", "42", 2000),
      row(2, "Beta", "42", 2001),
      row(3, "Beta", nil, 2000),
      row(4, "Beta")
    ]

    assert ids(CanonicalCards.collapse(rows)) == [2]
    assert ids(CanonicalCards.collapse([row(1, "Title", nil, 2000), row(2, "Title")])) == [1]

    assert ids(
             CanonicalCards.collapse([
               row(1, "Title", nil, 2000),
               row(2, "Title", nil, 2001),
               row(3, "Title")
             ])
           ) == [1, 2, 3]
  end

  test "an undated TMDB anchor cannot bridge conflicting dated groups" do
    rows = [row(1, "Thing", "42"), row(2, "Thing", nil, 1982), row(3, "Thing", nil, 2011)]

    for permutation <- permutations(rows) do
      assert ids(CanonicalCards.collapse(permutation)) == [1, 2, 3]
    end
  end

  test "placeholder names remain independent and representative score is preserved" do
    assert ids(CanonicalCards.collapse([row(1, "+18 XXX"), row(2, "+18 XXX")])) == [1, 2]

    rows = [
      row(1, "Alpha", nil, 2000),
      %{row(2, "Alpha", nil, 2000) | rating: Decimal.new("8")},
      row(3, "Alpha", "42")
    ]

    assert ids(CanonicalCards.collapse(rows)) == [3]
  end

  defp row(id, title, tmdb \\ nil, year \\ nil),
    do: %{id: id, name: title, title: title, tmdb_id: tmdb, year: year, rating: nil}

  defp ids(rows), do: Enum.sort(Enum.map(rows, & &1.id))
  defp permutations([]), do: [[]]

  defp permutations(rows),
    do: for(row <- rows, tail <- permutations(rows -- [row]), do: [row | tail])
end
