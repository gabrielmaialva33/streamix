defmodule Streamix.Iptv.Sync.Series.EnrichmentTest do
  # TMDB stays disabled in tests, so a series without a listed id stays unmatched.
  use Streamix.DataCase, async: true

  import Streamix.IptvFixtures

  alias Streamix.Iptv.{Episode, Season, SeriesAsset}
  alias Streamix.Iptv.Sync.Series.SeasonsEpisodes

  setup do
    %{provider: global_provider_fixture()}
  end

  test "the id in the episode titles replaces a wrong match and what came with it", %{
    provider: provider
  } do
    # Production, 2027-01-01: Yellowstone carried Severance's id.
    series =
      series_content_fixture(provider, %{
        name: "Yellowstone 2018",
        tmdb_id: "95396",
        tagline: "Of Severance",
        plot: "Dutton"
      })

    Repo.insert!(%SeriesAsset{
      series_id: series.id,
      asset_type: "backdrop",
      url: "https://image.example/severance.jpg",
      position: 0
    })

    assert {:ok, _counts} = SeasonsEpisodes.sync(series, response(["73586", "73586"]))
    episode = first_episode(series)

    episode
    |> Ecto.Changeset.change(
      tmdb_title: "Good News About Hell",
      tmdb_enriched: true,
      duration_secs: 1300
    )
    |> Repo.update!()

    assert %{tmdb_id: "73586", tagline: nil, plot: "Dutton"} = Repo.reload!(series)
    assert Repo.aggregate(SeriesAsset, :count) == 0
    assert episode.title == "Yellowstone 2018 - S01E0001"

    # A panel that later corrects the id takes the episode names along.
    assert {:ok, _counts} =
             SeasonsEpisodes.sync(Repo.reload!(series), response(["73587", "73587"]))

    assert %{tmdb_title: nil, tmdb_enriched: false, duration_secs: nil} = Repo.reload!(episode)
  end

  test "the same id changes nothing and conflicting ids are ignored", %{provider: provider} do
    series = series_content_fixture(provider, %{tmdb_id: "73586", tagline: "Right"})

    assert {:ok, _counts} = SeasonsEpisodes.sync(series, response(["73586", "73586"]))
    assert %{tmdb_id: "73586", tagline: "Right"} = Repo.reload!(series)

    assert {:ok, _counts} = SeasonsEpisodes.sync(series, response(["1", "2"]))
    assert %{tmdb_id: "73586", tagline: "Right"} = Repo.reload!(series)
  end

  defp response(ids) do
    episodes =
      for {id, number} <- Enum.with_index(ids, 1) do
        %{
          "id" => number,
          "episode_num" => number,
          "title" => "Yellowstone 2018 - S01E000#{number} - TMDB ID: #{id}"
        }
      end

    %{"info" => %{}, "seasons" => [], "episodes" => %{"1" => episodes}}
  end

  defp first_episode(series) do
    Repo.one!(
      from(e in Episode,
        join: s in Season,
        on: s.id == e.season_id,
        where: s.series_id == ^series.id and e.episode_num == 1
      )
    )
  end
end
