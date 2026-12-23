defmodule Streamix.Animezey.Sync.NormalizerTest do
  use ExUnit.Case, async: true

  alias Streamix.Animezey.Sync.Normalizer

  @now ~U[2026-12-22 12:00:00Z]

  test "maps the upstream TMDB match and selected file without another metadata lookup" do
    detail = %{
      "media" => %{
        "mediaKey" => "tmdb:movie:347201",
        "provider" => "tmdb",
        "externalId" => "347201",
        "titlePt" => "Boruto: Naruto o Filme",
        "releaseYear" => 2015,
        "overviewPt" => "Sinopse",
        "posterPath" => "/poster.jpg",
        "rating" => 7.8,
        "runtimeMinutes" => 95
      },
      "files" => [
        %{
          "id" => "z1_movie",
          "name" => "Boruto.2015.1080p.mkv",
          "mimeType" => "video/x-matroska",
          "isFolder" => false
        }
      ],
      "versions" => []
    }

    assert {:ok, attrs} = Normalizer.movie(detail, @now)
    assert attrs.tmdb_id == "347201"
    assert attrs.name == "Boruto: Naruto o Filme"
    assert attrs.gindex_path == "z1_movie"
    assert attrs.stream_icon == "https://image.tmdb.org/t/p/w500/poster.jpg"
    assert attrs.duration_secs == 5_700
    assert attrs.container_extension == "mkv"
    assert attrs.tmdb_searched_at == @now
    assert attrs.tmdb_details_at == @now
    assert attrs.stream_id > 0
  end

  test "deduplicates releases into seasons while keeping stable file identities" do
    first = episode_file("z1_ep1", 1, "Episódio um")
    duplicate = episode_file("z1_ep1_other_release", 1, "Outra release")
    second = episode_file("z1_ep2", 2, "Episódio dois")

    detail = %{
      "media" => %{
        "mediaKey" => "anilist:anime:20",
        "provider" => "anilist",
        "externalId" => "20",
        "anilistId" => 20,
        "titlePt" => "Naruto"
      },
      "activeVersionId" => "preferred",
      "files" => [],
      "versions" => [
        %{"id" => "other", "seasonNum" => 1, "files" => [duplicate]},
        %{"id" => "preferred", "seasonNum" => 1, "files" => [first, second]}
      ]
    }

    assert {:ok, content} = Normalizer.series(detail, @now)
    assert content.series.anilist_id == 20
    assert content.series.tmdb_id == nil

    assert [%{season: %{season_number: 1, episode_count: 2}, episodes: episodes}] =
             content.seasons

    assert Enum.map(episodes, & &1.episode_num) == [1, 2]
    assert Enum.map(episodes, & &1.gindex_path) == ["z1_ep1", "z1_ep2"]

    assert Enum.map(episodes, & &1.episode_id) ==
             Enum.map(episodes, &Normalizer.stable_id(["episode", &1.gindex_path]))
  end

  test "ignores subtitles and artwork when choosing a movie file" do
    subtitle = %{
      "id" => "z1_subtitle",
      "name" => "Boruto.srt",
      "mimeType" => "application/x-subrip",
      "isFolder" => false
    }

    artwork = %{
      "id" => "z1_artwork",
      "name" => "backdrop.jpg",
      "mimeType" => "image/jpeg",
      "isFolder" => false
    }

    video = %{
      "id" => "z1_movie",
      "name" => "Boruto.mkv",
      "mimeType" => "video/x-matroska",
      "isFolder" => false
    }

    detail = %{
      "media" => %{"mediaKey" => "tmdb:movie:347201"},
      "files" => [subtitle, artwork, video],
      "versions" => []
    }

    assert {:ok, attrs} = Normalizer.movie(detail, @now)
    assert attrs.gindex_path == "z1_movie"

    assert {:error, :no_playable_files} =
             Normalizer.movie(%{detail | "files" => [subtitle, artwork]}, @now)
  end

  test "recovers unnumbered episodes without displacing numbered ones" do
    numbered = episode_file("z1_ep1", 1, "Episódio um")

    unnumbered =
      for {id, name} <- [{"z1_copy", "01 - Outra cópia.mkv"}, {"z1_ep2", "02 - Dois.mkv"}] do
        id
        |> episode_file(nil, nil)
        |> Map.merge(%{"name" => name, "seasonNum" => nil, "path" => "/Show/S01/" <> name})
      end

    detail = %{
      "media" => %{"mediaKey" => "tmdb:tv:1", "provider" => "tmdb", "externalId" => "1"},
      "files" => unnumbered ++ [numbered],
      "versions" => [%{"id" => "v", "needsSync" => true, "files" => []}]
    }

    assert {:ok, %{seasons: [%{episodes: episodes}], complete: false}} =
             Normalizer.series(detail, @now)

    assert Enum.sort(Enum.map(episodes, &{&1.episode_num, &1.gindex_path})) ==
             [{1, "z1_ep1"}, {2, "z1_ep2"}]
  end

  test "skips media with no playable file" do
    detail = %{"media" => %{"mediaKey" => "tmdb:movie:1"}, "files" => [], "versions" => []}
    assert {:error, :no_playable_files} = Normalizer.movie(detail, @now)
    assert {:error, :no_episode_files} = Normalizer.series(detail, @now)
  end

  defp episode_file(id, episode_num, title) do
    %{
      "id" => id,
      "name" => "Naruto - #{episode_num}.mp4",
      "mimeType" => "video/mp4",
      "isFolder" => false,
      "seasonNum" => 1,
      "episodeNum" => episode_num,
      "episodeTitle" => title
    }
  end
end
