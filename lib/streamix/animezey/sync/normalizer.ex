defmodule Streamix.Animezey.Sync.Normalizer do
  @moduledoc false

  import Bitwise, only: [&&&: 2]

  alias Streamix.Animezey.Sync.EpisodeNumber

  @tmdb_image_base "https://image.tmdb.org/t/p/w500"
  @video_extensions ~w(.avi .m2ts .m4v .mkv .mov .mp4 .mpeg .mpg .ogv .ts .webm .wmv)

  def movie(%{"media" => media} = detail, now) do
    with {:ok, file} <- first_file(detail),
         media_key when is_binary(media_key) and media_key != "" <- required(media, "mediaKey") do
      {:ok,
       %{
         stream_id: media_id(media, "movie"),
         name: media_title(media),
         title: media_title(media),
         year: media["releaseYear"],
         stream_icon: image_url(media["posterPath"]),
         rating: media["rating"],
         plot: overview(media),
         duration_secs: seconds(media["runtimeMinutes"]),
         tmdb_id: external_id(media, "tmdb"),
         youtube_trailer: media["trailerKey"],
         tagline: media["tagline"],
         content_rating: media["certification"],
         container_extension: extension(file),
         gindex_path: file["id"],
         dead_since: nil,
         tmdb_searched_at: metadata_timestamp(media, now),
         tmdb_miss_reason: metadata_miss_reason(media),
         tmdb_details_at: details_timestamp(media, now)
       }}
    else
      {:error, _reason} = error -> error
      _invalid -> {:error, :invalid_media}
    end
  end

  def movie(_detail, _now), do: {:error, :invalid_media}

  def series(%{"media" => media} = detail, now) do
    with media_key when is_binary(media_key) and media_key != "" <- media["mediaKey"],
         [_ | _] = episodes <- episodes(detail) do
      seasons =
        episodes
        |> Enum.group_by(& &1.season_number)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map(fn {season_number, season_episodes} ->
          %{
            season: %{
              season_number: season_number,
              name: "Temporada #{season_number}",
              episode_count: length(season_episodes)
            },
            episodes: Enum.map(season_episodes, &Map.fetch!(&1, :attrs))
          }
        end)

      {:ok,
       %{
         series: %{
           series_id: media_id(media, "series"),
           name: media_title(media),
           title: media_title(media),
           year: media["releaseYear"],
           cover: image_url(media["posterPath"]),
           rating: media["rating"],
           plot: overview(media),
           youtube_trailer: media["trailerKey"],
           tmdb_id: external_id(media, "tmdb"),
           anilist_id: media["anilistId"],
           tagline: media["tagline"],
           content_rating: media["certification"],
           gindex_path: media_key,
           tmdb_searched_at: metadata_timestamp(media, now),
           tmdb_miss_reason: metadata_miss_reason(media),
           tmdb_details_at: details_timestamp(media, now)
         },
         seasons: seasons,
         complete: complete?(detail)
       }}
    else
      _invalid -> {:error, :no_episode_files}
    end
  end

  def series(_detail, _now), do: {:error, :invalid_media}

  @doc """
  Whether Animezey sent every file of the title. It loads some versions on
  demand and flags the ones it has not read from Drive yet.
  """
  def complete?(detail) do
    detail |> Map.get("versions", []) |> List.wrap() |> Enum.all?(&(&1["needsSync"] != true))
  end

  def stable_id(parts) do
    value = parts |> Enum.join(":") |> then(&:crypto.hash(:sha256, &1))
    <<unsigned::unsigned-big-integer-size(64), _rest::binary>> = value
    unsigned &&& 0x7FFFFFFF
  end

  defp first_file(detail) do
    case detail |> playable_files() |> List.first() do
      nil -> {:error, :no_playable_files}
      {_season, file} -> {:ok, file}
    end
  end

  defp episodes(detail) do
    detail
    |> playable_files()
    # A number read from a file name never takes the place of one Animezey sent.
    |> Enum.split_with(fn {_season, file} -> is_integer(file["episodeNum"]) end)
    |> then(fn {numbered, unnumbered} -> numbered ++ unnumbered end)
    |> Enum.reduce([], fn {version_season, file}, acc ->
      case episode_position(file, version_season) do
        {season, episode} when is_integer(season) and season > 0 and episode > 0 ->
          attrs = %{
            episode_id: stable_id(["episode", file["id"]]),
            episode_num: episode,
            title: file["episodeTitle"] || file["cleanName"] || "Episódio #{episode}",
            name: file["name"] || file["cleanName"] || "Episódio #{episode}",
            plot: file["episodeOverview"],
            still_path: image_url(file["stillPath"]),
            container_extension: extension(file),
            gindex_path: file["id"],
            dead_since: nil
          }

          [%{season_number: season, episode_number: episode, attrs: attrs} | acc]

        _invalid ->
          acc
      end
    end)
    |> Enum.reverse()
    |> Enum.uniq_by(&{&1.season_number, &1.episode_number})
  end

  defp episode_position(%{"episodeNum" => episode} = file, version_season)
       when is_integer(episode),
       do: {file["seasonNum"] || version_season || 1, episode}

  defp episode_position(file, version_season) do
    with {season, episode} <- EpisodeNumber.parse(file),
         do: {file["seasonNum"] || season || version_season || 1, episode}
  end

  defp playable_files(detail) do
    active_version_id = detail["activeVersionId"]

    versions =
      detail
      |> Map.get("versions", [])
      |> List.wrap()
      |> Enum.sort_by(fn version -> if version["id"] == active_version_id, do: 0, else: 1 end)

    version_files =
      Enum.flat_map(versions, fn version ->
        version |> Map.get("files", []) |> List.wrap() |> Enum.map(&{version["seasonNum"], &1})
      end)

    top_level = detail |> Map.get("files", []) |> List.wrap() |> Enum.map(&{nil, &1})

    (top_level ++ version_files)
    |> Enum.filter(fn {_season, file} -> playable_file?(file) end)
    |> Enum.uniq_by(fn {_season, file} -> file["id"] end)
  end

  defp playable_file?(file) do
    is_map(file) and file["isFolder"] == false and is_binary(file["id"]) and file["id"] != "" and
      video_file?(file)
  end

  defp video_file?(%{"mimeType" => "video/" <> _rest}), do: true
  defp video_file?(file), do: video_extension?(file["name"])

  defp video_extension?(name) when is_binary(name) do
    extension = name |> Path.extname() |> String.downcase()
    extension in @video_extensions
  end

  defp video_extension?(_name), do: false

  defp required(map, key) do
    case map[key] do
      value when is_binary(value) and value != "" -> value
      _invalid -> nil
    end
  end

  defp media_title(media),
    do: media["titlePt"] || media["titleOriginal"] || required(media, "mediaKey")

  defp overview(media), do: media["overviewPt"] || media["overview"]
  defp seconds(minutes) when is_integer(minutes) and minutes > 0, do: minutes * 60
  defp seconds(_minutes), do: nil

  defp external_id(%{"provider" => provider, "externalId" => id}, expected)
       when provider == expected,
       do: id

  defp external_id(_media, _expected), do: nil

  @doc "The `stream_id` (movie) or `series_id` (series) a title is stored under."
  def media_id(media, kind) do
    case {media["provider"], external_integer_id(media)} do
      {"tmdb", id} when is_integer(id) -> id
      {"anilist", id} when is_integer(id) -> -id
      _other -> stable_id([kind, media["mediaKey"]])
    end
  end

  defp external_integer_id(media) do
    case Integer.parse(to_string(media["externalId"] || media["anilistId"] || "")) do
      {id, ""} when id > 0 -> id
      _invalid -> nil
    end
  end

  defp metadata_timestamp(%{"provider" => provider}, now) when provider in ["tmdb", "anilist"],
    do: now

  defp metadata_timestamp(_media, _now), do: nil

  defp details_timestamp(%{"provider" => "tmdb"}, now), do: now
  defp details_timestamp(_media, _now), do: nil

  defp metadata_miss_reason(%{"provider" => "anilist"}), do: "anilist_match"
  defp metadata_miss_reason(_media), do: nil

  defp image_url("/" <> _rest = path), do: @tmdb_image_base <> path
  defp image_url(path) when is_binary(path) and path != "", do: path
  defp image_url(_path), do: nil

  defp extension(file) do
    case file["name"]
         |> to_string()
         |> Path.extname()
         |> String.trim_leading(".")
         |> String.downcase() do
      "" -> mime_extension(file["mimeType"])
      extension -> extension
    end
  end

  defp mime_extension("video/x-matroska"), do: "mkv"
  defp mime_extension("video/mp4"), do: "mp4"
  defp mime_extension("video/webm"), do: "webm"
  defp mime_extension(_mime_type), do: "mp4"
end
