defmodule StreamixWeb.PlayerHelpersEmbedTest do
  use Streamix.DataCase, async: false

  import Streamix.IptvFixtures

  alias Streamix.Providers
  alias StreamixWeb.PlayerHelpers

  setup do
    original = Application.get_env(:streamix, :embed_providers, [])
    enabled = Keyword.put(original, :enabled, true)
    Application.put_env(:streamix, :embed_providers, enabled)
    on_exit(fn -> Application.put_env(:streamix, :embed_providers, original) end)

    provider = global_provider_fixture()
    movie = provider |> movie_fixture(%{tmdb_id: "550"}) |> Repo.preload(:provider)
    %{movie: movie, provider: provider}
  end

  test "manual sources are ordered and resolve without a StreamToken", %{movie: movie} do
    assert [bingeapi, viduki] = PlayerHelpers.embed_sources("movie", movie)
    assert bingeapi.reference == "embed:bingeapi"
    assert viduki.reference == "embed:viduki"

    assert PlayerHelpers.find_embed_source("movie", movie, "embed:viduki").id == viduki.id
    assert PlayerHelpers.find_embed_source("movie", movie, "embed:unknown") == nil

    assert PlayerHelpers.resolve_stream_url("movie", movie, bingeapi.provider, nil) ==
             {:ok, "https://bingeapi.st/embed/movie/550"}

    assert PlayerHelpers.resolve_stream_url("movie", movie, viduki.provider, nil) ==
             {:ok, "https://www.viduki.net/1/movie/550"}
  end

  test "automatic failover candidates never contain embeds", %{movie: movie} do
    assert PlayerHelpers.embed_sources("movie", movie) != []

    assert "movie"
           |> PlayerHelpers.failover_sources(movie, nil)
           |> Enum.all?(&(Map.get(&1.provider, :provider_type) != :embed))
  end

  test "episode manual sources use series TMDB and both providers", %{provider: provider} do
    series = series_content_fixture(provider, %{tmdb_id: "1399"})
    episode = %{id: 42, episode_num: 1, season: %{season_number: 1, series: series}}

    assert [bingeapi, viduki] = PlayerHelpers.embed_sources("episode", episode)

    assert PlayerHelpers.resolve_stream_url("episode", episode, bingeapi.provider, nil) ==
             {:ok, "https://bingeapi.st/embed/tv/1399/1/1"}

    assert PlayerHelpers.resolve_stream_url("episode", episode, viduki.provider, nil) ==
             {:ok, "https://www.viduki.net/1/tv/1399/1/1"}
  end

  test "migration seeds embed choices without adding catalog-less providers to catalog listings" do
    assert Enum.map(Providers.list_embed_providers(), & &1.name) == ["BingeAPI", "Viduki"]
    refute Enum.any?(Providers.list_public_providers(), &(&1.provider_type == :embed))
    refute Enum.any?(Providers.list_visible_providers(), &(&1.provider_type == :embed))
  end
end
