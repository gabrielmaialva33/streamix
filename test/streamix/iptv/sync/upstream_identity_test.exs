defmodule Streamix.Iptv.Sync.UpstreamIdentityTest do
  use ExUnit.Case, async: true

  alias Streamix.Iptv.Sync.UpstreamIdentity

  defp identity(name, attrs \\ %{}), do: UpstreamIdentity.new(Map.put(attrs, :name, name))

  test "reads the release year out of every form a supplier writes it in" do
    for name <- ["Shrek", "Shrek (2001)", "Shrek - 2001", "SHREK  2001"] do
      assert %{title: "shrek"} = identity(name)
    end

    assert identity("Shrek (2001)").year == 2001
    assert identity("Shrek - 2001").year == 2001
    assert identity("Shrek 2001").year == 2001
  end

  test "keeps the variant tags in the title and drops them from the loose form" do
    assert %{title: "shrek [l]", loose: "shrek", year: 2001} = identity("Shrek [L] - 2001")
  end

  test "a number that is part of the title is not a year" do
    assert identity("1917").title == "1917"
    assert identity("Blade Runner 2049").title == "blade runner 2049"

    assert UpstreamIdentity.same_work?(
             identity("Wonder Woman 1984"),
             identity("Wonder Woman 1984 - 2020")
           )
  end

  test "different years in the names are different works" do
    refute UpstreamIdentity.same_work?(identity("Duna (1984)"), identity("Duna 2021"))
    assert UpstreamIdentity.same_work?(identity("Duna"), identity("Duna [L] - 2021"))
    assert UpstreamIdentity.same_work?(identity("Duna 2020"), identity("Duna 2021"))
    refute UpstreamIdentity.same_work?(identity("Duna"), identity("Shrek"))
  end

  test "a stored year is a hint and never contradicts the name" do
    stored = identity("Vida Remota", %{year: 2020})

    assert %{year: nil, hint: 2020} = stored
    assert UpstreamIdentity.same_work?(stored, identity("Vida Remota 2016"))
  end

  test "titles without Latin letters only match as listed" do
    refute UpstreamIdentity.same_work?(identity("!!!"), identity("???"))
    assert UpstreamIdentity.same_work?(identity("!!!"), identity("!!!"))
  end
end
