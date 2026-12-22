defmodule StreamixWeb.Catalog.EmbedUrlsTest do
  use ExUnit.Case, async: true

  alias StreamixWeb.Catalog.EmbedUrls

  @bingeapi %{
    slug: "bingeapi",
    server_info: %{
      "slug" => "bingeapi",
      "origin" => "https://bingeapi.st",
      "movie_template" => "https://bingeapi.st/embed/movie/{id}",
      "episode_template" => "https://bingeapi.st/embed/tv/{id}/{season}/{episode}"
    }
  }

  @viduki %{
    slug: "viduki",
    server_info: %{
      "slug" => "viduki",
      "origin" => "https://www.viduki.net",
      "movie_template" => "https://www.viduki.net/1/movie/{id}",
      "episode_template" => "https://www.viduki.net/1/tv/{id}/{season}/{episode}"
    }
  }

  test "builds BingeAPI and Viduki movie URLs with TMDB ids" do
    movie = %{tmdb_id: "550"}

    assert EmbedUrls.build(@bingeapi, "movie", movie) ==
             {:ok, "https://bingeapi.st/embed/movie/550"}

    assert EmbedUrls.build(@viduki, "movie", movie) ==
             {:ok, "https://www.viduki.net/1/movie/550"}
  end

  test "falls back to a valid IMDb id and rejects malformed external ids" do
    assert EmbedUrls.build(@bingeapi, "movie", %{tmdb_id: nil, imdb_id: "tt0137523"}) ==
             {:ok, "https://bingeapi.st/embed/movie/tt0137523"}

    assert EmbedUrls.build(@bingeapi, "movie", %{tmdb_id: "550?admin=true"}) ==
             {:error, :missing_external_id}

    assert EmbedUrls.build(@bingeapi, "movie", %{imdb_id: "0137523"}) ==
             {:error, :missing_external_id}
  end

  test "builds episode URLs from the series id, season and episode" do
    episode = %{
      tmdb_id: 999_999,
      episode_num: 3,
      season: %{season_number: 2, series: %{tmdb_id: "1399"}}
    }

    assert EmbedUrls.build(@bingeapi, "episode", episode) ==
             {:ok, "https://bingeapi.st/embed/tv/1399/2/3"}

    assert EmbedUrls.build(@viduki, "episode", episode) ==
             {:ok, "https://www.viduki.net/1/tv/1399/2/3"}
  end

  test "uses series IMDb fallback and validates episode coordinates" do
    episode = %{
      episode_num: 1,
      season: %{season_number: 1, series: %{tmdb_id: nil, imdb_id: "tt0903747"}}
    }

    assert EmbedUrls.build(@viduki, "episode", episode) ==
             {:ok, "https://www.viduki.net/1/tv/tt0903747/1/1"}

    assert EmbedUrls.build(@viduki, "episode", put_in(episode.episode_num, 0)) ==
             {:error, :invalid_episode}

    assert EmbedUrls.build(@viduki, "episode", %{episode_num: 1}) ==
             {:error, :missing_external_id}
  end

  test "refuses insecure, credentialed, cross-origin or unexpanded templates" do
    for template <- [
          "http://bingeapi.st/embed/movie/{id}",
          "https://user:secret@bingeapi.st/embed/movie/{id}",
          "https://attacker.example/embed/movie/{id}",
          "https://bingeapi.st/embed/movie/{missing}"
        ] do
      provider = put_in(@bingeapi.server_info["movie_template"], template)

      assert EmbedUrls.build(provider, "movie", %{tmdb_id: 550}) ==
               {:error, :invalid_embed_url}
    end
  end

  test "exposes stable manual references and origins" do
    assert EmbedUrls.reference(@bingeapi) == "embed:bingeapi"
    assert EmbedUrls.origin("https://www.viduki.net/1/movie/550") == "https://www.viduki.net"

    assert EmbedUrls.origin("https://bingeapi.st:8443/embed/movie/550") ==
             "https://bingeapi.st:8443"
  end
end
