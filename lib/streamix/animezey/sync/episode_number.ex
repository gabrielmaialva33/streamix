defmodule Streamix.Animezey.Sync.EpisodeNumber do
  @moduledoc """
  Reads an episode number from a file's name when Animezey sends none.

  Animezey leaves `episodeNum` empty for names its own matcher does not
  understand, which on some cartoons is most of the files. Only unambiguous
  shapes are read; specials and half episodes (`05.5`, `492B`) stay unnumbered.
  """

  @season_episode ~r/(?<![\p{L}\d])s(\d{1,2})[ ._-]?e(\d{1,4})(?!\d)/iu
  @episode_tag ~r/(?<![\p{L}\d])e(\d{1,4})(?![\p{L}\d])/iu
  @leading ~r/^(?:\[[^\]]*\]\s*)*(\d{1,4})(?:\s*[-_]\s*|\s+|\.\s+)\p{L}/u
  # A bare 19xx or 20xx before the tags is part of the title.
  @before_tag ~r/[ _-](?!(?:19|20)\d\d)(\d{1,4})[ _]*[\[(]/u

  @season_folder ~r/^(?:s|season\s*|temporada\s*)(\d{1,2})(?!\d)/iu
  @ordinal_season_folder ~r/^(\d{1,2})\s*[ªaº°]?\s*temporada/iu
  @specials_folder ~r/^(?:especia(?:l|is)|specials?|extras?|ovas?)(?!\p{L})/iu

  @doc "Returns `{season | nil, episode}`, or `nil` when the name has no clear number."
  @spec parse(map()) :: {pos_integer() | nil, pos_integer()} | nil
  def parse(%{"name" => name} = file) when is_binary(name) do
    folder = parent_folder(file["path"])

    if Regex.match?(@specials_folder, folder), do: nil, else: from_name(name, folder)
  end

  def parse(_file), do: nil

  defp from_name(name, folder) do
    case Regex.run(@season_episode, name, capture: :all_but_first) do
      [season, episode] ->
        numbered(positive(season), positive(episode))

      nil ->
        numbered(
          first_number([@season_folder, @ordinal_season_folder], folder),
          first_number([@episode_tag, @leading, @before_tag], name)
        )
    end
  end

  defp numbered(_season, nil), do: nil
  defp numbered(season, episode), do: {season, episode}

  defp first_number(patterns, value) do
    Enum.find_value(patterns, fn pattern ->
      case Regex.run(pattern, value, capture: :all_but_first) do
        [number] -> positive(number)
        nil -> nil
      end
    end)
  end

  defp positive(digits) do
    case String.to_integer(digits) do
      0 -> nil
      number -> number
    end
  end

  defp parent_folder(path) when is_binary(path),
    do: path |> Path.dirname() |> Path.basename() |> String.trim()

  defp parent_folder(_path), do: ""
end
