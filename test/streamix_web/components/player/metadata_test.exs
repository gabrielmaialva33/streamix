defmodule StreamixWeb.PlayerComponents.MetadataTest do
  use ExUnit.Case, async: true

  alias StreamixWeb.PlayerComponents.Metadata

  test "keeps signed and torrent URLs inside the application proxy contract" do
    signed = "/api/stream/proxy?token=signed-value"
    torrent = "/api/stream/torrent/abc123"

    assert Metadata.proxy_url(signed, :movie) == signed
    assert Metadata.proxy_url(torrent, :torrent) == torrent

    direct = "https://provider.example/movie name.mkv"
    proxy_base = Application.get_env(:streamix, :stream_proxy_url, "https://source.mahina.fun")

    assert Metadata.proxy_url(direct, :movie) ==
             "#{proxy_base}/proxy?url=#{URI.encode_www_form(direct)}"
  end

  test "derives stable stream hints from content and provider metadata" do
    assert Metadata.stream_type_hint(:live_channel, %{}, :xtream) == "ts"
    assert Metadata.stream_type_hint(:torrent, %{}, :torrent) == "mp4"

    assert Metadata.stream_type_hint(:gindex, %{gindex_path: "/Filmes/Movie.MKV"}, "gindex") ==
             "mkv"

    assert Metadata.stream_type_hint(:movie, %{container_extension: "avi"}, :xtream) == "avi"
  end

  test "names the Drive-backed catalog the way the browser player knows it" do
    assert Metadata.source_type(:animezey, :gindex) == "gindex"
    assert Metadata.source_type("animezey", :gindex_episode) == "gindex"
    assert Metadata.source_type(:xtream, :movie) == "xtream"
    assert Metadata.source_type(nil, :live_channel) == "live_channel"
  end

  test "a minted gateway URL names its own format over the content hint" do
    hls = "https://streamix.example/api/stream/hls/master.m3u8?token=abc"
    proxy = "https://streamix.example/api/stream/proxy?token=abc"
    direct = "https://streamix.example/api/stream/vod/direct.mkv?token=abc"

    # A live channel defaults to TS; one minted on the HLS gateway is HLS.
    assert Metadata.stream_type(hls, :live_channel, %{}, :xtream) == "m3u8"
    assert Metadata.stream_type(proxy, :live_channel, %{}, :xtream) == "ts"

    # A probed movie listed as mp4 may be HLS, or a direct file of another container.
    assert Metadata.stream_type(hls, :movie, %{container_extension: "mp4"}, :xtream) == "m3u8"
    assert Metadata.stream_type(direct, :movie, %{container_extension: "mp4"}, :xtream) == "mkv"
    assert Metadata.stream_type(proxy, :movie, %{container_extension: "avi"}, :xtream) == "avi"
    assert Metadata.stream_type(nil, :live_channel, %{}, :xtream) == "ts"
  end

  test "drops the release year and supplier codes from what the player bar shows" do
    episode = %{
      title: "Yellowstone 2018 - S01E0001",
      tmdb_title: "Amanhecer",
      episode_num: 1,
      season: %{season_number: 1, series: %{name: "Yellowstone 2018", title: nil, year: 2018}}
    }

    assert Metadata.title(episode, :episode) == "Amanhecer"
    assert Metadata.title(%{episode | tmdb_title: nil}, :episode) == "Episódio 1"
    assert Metadata.subtitle(episode, :episode) == "Yellowstone - T1:E1"
    assert Metadata.title(%{name: "River - 2021", title: nil}, :movie) == "River"
  end

  test "builds episode title and subtitle from nested context" do
    episode = %{
      episode_num: 3,
      season: %{season_number: 2, series: %{name: "Example Series"}}
    }

    assert Metadata.title(episode, :episode) == "Episódio 3"
    assert Metadata.episode_subtitle(episode) == "T2:E3"
    assert Metadata.subtitle(episode, :episode) == "Example Series - T2:E3"
  end
end
