defmodule Streamix.Iptv.Content.ListedTitleTest do
  use ExUnit.Case, async: true

  alias Streamix.Iptv.Content.ListedTitle

  test "splits the year in every form suppliers write it" do
    assert ListedTitle.split("Duna (2021)") == {"Duna", 2021}
    assert ListedTitle.split("Duna - 2021") == {"Duna", 2021}
    assert ListedTitle.split("Duna  2021") == {"Duna", 2021}
    assert ListedTitle.split("Duna") == {"Duna", nil}
    assert ListedTitle.split("1917") == {"1917", nil}
    assert ListedTitle.split("Blade Runner 2049") == {"Blade Runner 2049", nil}
  end

  test "a bare number that contradicts the known year belongs to the title" do
    assert ListedTitle.split("Wonder Woman 1984", 2020) == {"Wonder Woman 1984", 2020}
    assert ListedTitle.split("Yellowstone 2018", 2018) == {"Yellowstone", 2018}
    assert ListedTitle.split("Yellowstone 2018", 2019) == {"Yellowstone", 2018}
  end

  test "an explicit year outranks the known one" do
    assert ListedTitle.split("River - 2021", 2027) == {"River", 2021}
    assert ListedTitle.explicit_year("River - 2021") == 2021
    assert ListedTitle.explicit_year("River (2021)") == 2021
    assert ListedTitle.explicit_year("River 2021") == nil
    assert ListedTitle.explicit_year(nil) == nil
  end

  test "the search term leaves out tags and quality" do
    assert ListedTitle.search_term("Duna 4K [HDR] - 2021", nil) == {"Duna", 2021}
    assert ListedTitle.search_term("FBI [L] 2018", 2018) == {"FBI", 2018}
    assert ListedTitle.search_term("Shrek", 2001) == {"Shrek", 2001}
    assert ListedTitle.search_term("[L]", nil) == {"[L]", nil}
  end
end
