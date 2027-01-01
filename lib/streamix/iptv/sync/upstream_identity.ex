defmodule Streamix.Iptv.Sync.UpstreamIdentity do
  @moduledoc """
  Recognizes the same movie or series across two listings of one supplier.

  Upstream ids are not stable: a supplier that reimports its library hands out
  new ones, and writes the release year as `Title`, `Title (2018)`,
  `Title - 2018` or `Title 2018` depending on the import. The identity keeps the
  year apart from the title so those forms compare equal.
  """

  alias Streamix.Iptv.Content.VariantCards

  @tagged_year ~r/\(\s*((?:19|20)\d{2})\s*\)/u
  @trailing_year ~r/^(.*?\S)\s+(?:-\s*)?((?:19|20)\d{2})$/u

  @type t :: %{
          whole: String.t(),
          title: String.t(),
          loose: String.t(),
          year: integer() | nil,
          tmdb_id: String.t() | nil,
          reliable?: boolean()
        }

  @doc """
  Builds the identity of a stored row or of the attrs made from a listed entry.

    * `whole` is the name as listed, year included
    * `title` leaves the year out and keeps `[L]`, `4K` and similar tags
    * `loose` also drops the tags, so every variant of a title shares it
  """
  @spec new(map()) :: t()
  def new(%{name: name} = content) do
    whole = squish(name)
    {title, year} = split_year(whole, known_year(content))

    %{
      whole: whole,
      title: title,
      loose: VariantCards.normalize_title(title),
      year: year,
      tmdb_id: known_tmdb_id(content),
      reliable?: VariantCards.reliable_title?(title)
    }
  end

  @doc "Whether two identities can be one work, whatever variant each one is."
  @spec same_work?(t(), t()) :: boolean()
  def same_work?(%{tmdb_id: id}, %{tmdb_id: id}) when is_binary(id), do: true

  def same_work?(left, right) do
    left.whole == right.whole or
      (left.loose != "" and left.loose == right.loose and compatible?(left, right))
  end

  @doc "Whether neither the TMDB ids nor the release years tell them apart."
  @spec compatible?(t(), t()) :: boolean()
  def compatible?(left, right) do
    same_or_missing?(left.tmdb_id, right.tmdb_id) and close_years?(left.year, right.year)
  end

  defp same_or_missing?(left, right), do: is_nil(left) or is_nil(right) or left == right

  # The supplier's year and the TMDB one often differ by one around New Year.
  defp close_years?(left, right), do: is_nil(left) or is_nil(right) or abs(left - right) <= 1

  # A stored year that contradicts the trailing number means the number belongs
  # to the title, as in "Wonder Woman 1984" (2020).
  defp split_year(whole, known) do
    case {Regex.run(@tagged_year, whole), Regex.run(@trailing_year, whole)} do
      {[tag, year], _trailing} ->
        {whole |> String.replace(tag, " ") |> squish(), known || String.to_integer(year)}

      {nil, [_all, title, digits]} ->
        year = String.to_integer(digits)

        if year <= Date.utc_today().year + 1 and close_years?(known, year),
          do: {title, known || year},
          else: {whole, known}

      {nil, nil} ->
        {whole, known}
    end
  end

  defp known_year(%{year: year}) when is_integer(year) and year > 0, do: year
  defp known_year(_content), do: nil

  defp known_tmdb_id(%{tmdb_id: id}) when is_binary(id) and id not in ["", "0"], do: id
  defp known_tmdb_id(_content), do: nil

  defp squish(name) do
    name |> String.downcase() |> String.replace(~r/\s+/u, " ") |> String.trim()
  end
end
