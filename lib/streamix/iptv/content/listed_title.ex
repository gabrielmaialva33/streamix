defmodule Streamix.Iptv.Content.ListedTitle do
  @moduledoc """
  Reads the name a supplier lists: which part is the title and which is the
  release year.

  Suppliers write the year as `Title (2018)`, `Title - 2018` or `Title 2018`.
  The first two are explicit. A bare number may belong to the title instead
  ("Wonder Woman 1984"), so callers that know the release year can tell them
  apart with `split/2`.
  """

  @tagged_year ~r/\(\s*((?:19|20)\d{2})\s*\)/u
  @dashed_year ~r/^(.*?\S)\s+[-–]\s*((?:19|20)\d{2})$/u
  @bare_year ~r/^(.*?\S)\s+((?:19|20)\d{2})$/u
  @tags ~r/\s*\[[^\]]*\]/u
  @trailing_quality ~r/\s+(?:4k|uhd|fhd|hd|2160p|1080p|720p|hdr10|hdr|dublado|legendado|dual audio)$/iu

  @doc """
  Splits a name into its title and the year written in it, `nil` without one.

  A bare year later than next year is part of the title ("Blade Runner 2049").
  """
  @spec split(String.t()) :: {String.t(), integer() | nil}
  def split(name) when is_binary(name) do
    name = squish(name)

    case explicit(name) || bare(name) do
      nil -> {name, nil}
      found -> found
    end
  end

  @doc """
  Like `split/1`, with the release year known from elsewhere: a bare number
  that contradicts it stays in the title.
  """
  @spec split(String.t(), integer() | nil) :: {String.t(), integer() | nil}
  def split(name, nil), do: split(name)

  def split(name, known_year) when is_binary(name) and is_integer(known_year) do
    name = squish(name)

    case {explicit(name), bare(name)} do
      {{_title, _year} = found, _bare} -> found
      {nil, {_title, year} = found} when abs(year - known_year) <= 1 -> found
      _other -> {name, known_year}
    end
  end

  @doc "The year a name states explicitly, as `(2018)` or `- 2018`."
  @spec explicit_year(String.t() | nil) :: integer() | nil
  def explicit_year(name) when is_binary(name) do
    case name |> squish() |> explicit() do
      {_title, year} -> year
      nil -> nil
    end
  end

  def explicit_year(_name), do: nil

  @doc """
  What to ask a metadata service for: the title without the year, `[L]` and
  similar tags or a quality suffix, and the year to ask with.
  """
  @spec search_term(String.t(), integer() | nil) :: {String.t(), integer() | nil}
  def search_term(name, known_year) when is_binary(name) do
    {title, year} = name |> String.replace(@tags, " ") |> split(known_year)

    case strip_quality(title) do
      "" -> {squish(name), known_year}
      title -> {title, year}
    end
  end

  defp explicit(name) do
    case {Regex.run(@tagged_year, name), Regex.run(@dashed_year, name)} do
      {[tag, year], _dashed} ->
        {name |> String.replace(tag, " ") |> squish(), String.to_integer(year)}

      {nil, [_all, title, year]} ->
        {title, String.to_integer(year)}

      {nil, nil} ->
        nil
    end
  end

  defp bare(name) do
    with [_all, title, digits] <- Regex.run(@bare_year, name),
         year = String.to_integer(digits),
         true <- year <= Date.utc_today().year + 1 do
      {title, year}
    else
      _other -> nil
    end
  end

  defp strip_quality(title) do
    case String.replace(title, @trailing_quality, "") do
      ^title -> title
      shorter -> strip_quality(shorter)
    end
  end

  defp squish(name), do: name |> String.replace(~r/\s+/u, " ") |> String.trim()
end
