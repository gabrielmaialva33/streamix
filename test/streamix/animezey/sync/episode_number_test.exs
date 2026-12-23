defmodule Streamix.Animezey.Sync.EpisodeNumberTest do
  use ExUnit.Case, async: true

  alias Streamix.Animezey.Sync.EpisodeNumber

  # Shapes taken from files Animezey lists without an `episodeNum`.
  for {path, expected} <- [
        {"/S/S02 - 1080p - HMAX/28-E30.Zorrato-Deep.Sleep.Droopy.1080p.mkv", {2, 30}},
        {"/S/Episódios/122 - O chocalho mágico.mkv", {nil, 122}},
        {"/S/3ª temporada/[HBO Max] Show (1998) - s03e21e22 [WEB-DL 1080p].mkv", {3, 21}},
        {"/S/S01/01 On Leather Wings (Asas de Couro).mp4", {1, 1}},
        {"/S/BDRip 1080p/[Fansub]_Vinland_Saga_09_[BDRip][1080p][457B44D0].mkv", {nil, 9}},
        {"/S/Especiais/01 - Especial de Natal.mkv", nil},
        {"/S/1080p x265/One Piece - 492B [1080p].mkv", nil},
        {"/S/1080p x264/One Piece - SP [1080p].mkv", nil},
        {"/S/396p/[B-F] ARIA - 05.5 [396p].mp4", nil},
        {"/S/BD/Blade Runner 2049 [1080p].mkv", nil}
      ] do
    test "reads #{Path.basename(path)}" do
      path = unquote(path)
      file = %{"name" => Path.basename(path), "path" => path}
      assert EpisodeNumber.parse(file) == unquote(Macro.escape(expected))
    end
  end

  test "ignores files without a name" do
    assert EpisodeNumber.parse(%{}) == nil
  end
end
