defmodule StreamixWeb.PlayerSourceFailoverTest do
  use ExUnit.Case, async: true

  alias StreamixWeb.PlayerSourceFailover

  test "switching to an Animezey source tells the player its source and container" do
    source = %{
      content: %{id: 7, gindex_path: "z1_opaque-file_id", container_extension: "mkv"},
      content_type: "gindex",
      provider: %{id: 2, name: "Animezey", provider_type: :animezey},
      stream_url: "/api/stream/proxy?token=signed"
    }

    assert %{source_type: "gindex", stream_type: "mkv", provider_id: 2} =
             PlayerSourceFailover.payload(source, 0, 1)
  end
end
