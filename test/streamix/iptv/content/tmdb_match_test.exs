defmodule Streamix.Iptv.Content.TmdbMatchTest do
  use Streamix.DataCase, async: true

  import Streamix.IptvFixtures

  alias Streamix.Iptv.Content.TmdbMatch
  alias Streamix.Iptv.{Movie, MovieAsset}

  test "a movie loses everything the match brought and keeps what was listed" do
    provider = global_provider_fixture()

    wrong =
      movie_fixture(provider, %{
        name: "River - 2021",
        plot: "Listed",
        tmdb_id: "1",
        imdb_id: "tt0000001",
        tagline: "Of another movie",
        content_rating: "18",
        tmdb_searched_at: DateTime.utc_now(:second)
      })

    other = movie_fixture(provider, %{tmdb_id: "2", tagline: "Right"})
    asset(wrong)
    asset(other)

    assert {:ok, 1} = TmdbMatch.forget(:movies, [wrong.id])

    assert %{name: "River - 2021", plot: "Listed"} = row = Repo.reload!(wrong)

    for field <- ~w(tmdb_id imdb_id tagline content_rating rating tmdb_searched_at)a do
      assert Map.fetch!(row, field) == nil, "#{field} was kept"
    end

    assert %Movie{tmdb_id: "2", tagline: "Right"} = Repo.reload!(other)
    assert Repo.all(from(a in MovieAsset, select: a.movie_id)) == [other.id]
  end

  test "nothing to forget is not an error" do
    assert TmdbMatch.forget(:movies, []) == {:ok, 0}
    assert TmdbMatch.forget(:series, []) == {:ok, 0}
  end

  defp asset(movie) do
    Repo.insert!(%MovieAsset{
      movie_id: movie.id,
      asset_type: "backdrop",
      url: "https://image.example/#{movie.id}.jpg",
      position: 0
    })
  end
end
