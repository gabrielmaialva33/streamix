defmodule Streamix.Iptv.Sync.UpstreamIdentity do
  @moduledoc """
  Recognizes the same movie or series across two listings of one supplier.

  Upstream ids are not stable: a supplier that reimports its library hands out
  new ones, and writes the release year as `Title`, `Title (2018)`,
  `Title - 2018` or `Title 2018` depending on the import. The identity keeps the
  year apart from the title so those forms compare equal.

  Only the name is evidence. The `year` and `tmdb_id` columns of a stored row
  usually come from our own TMDB search by title, which picks the wrong work
  often enough that a contradiction there says nothing; the column year is kept
  as `hint`, good for choosing between candidates and never for refusing one.
  """

  alias Streamix.Iptv.Content.VariantCards

  @tagged_year ~r/\(\s*((?:19|20)\d{2})\s*\)/u
  @trailing_year ~r/^(.*?\S)\s+(?:-\s*)?((?:19|20)\d{2})$/u

  @type t :: %{
          whole: String.t(),
          title: String.t(),
          loose: String.t(),
          year: integer() | nil,
          hint: integer() | nil,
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
    {title, year} = split_year(whole)

    %{
      whole: whole,
      title: title,
      loose: VariantCards.normalize_title(title),
      year: year,
      hint: year || Map.get(content, :year),
      reliable?: VariantCards.reliable_title?(title)
    }
  end

  @doc "Whether two identities can be one work, whatever variant each one is."
  @spec same_work?(t(), t()) :: boolean()
  def same_work?(left, right) do
    same_name?(left, right) or
      (left.loose != "" and left.loose == right.loose and compatible?(left, right))
  end

  @doc """
  Whether one name is the other, or the other without its year.

  That also settles numbers that belong to the title: "Wonder Woman 1984" and
  "Wonder Woman 1984 - 2020" are one name, although the first seems to have the
  year 1984.
  """
  @spec same_name?(t(), t()) :: boolean()
  def same_name?(left, right) do
    left.whole in [right.whole, right.title] or right.whole == left.title
  end

  @doc "Whether the years in the names do not tell them apart."
  @spec compatible?(t(), t()) :: boolean()
  # Suppliers disagree by one on releases around New Year.
  def compatible?(%{year: left}, %{year: right}) do
    is_nil(left) or is_nil(right) or abs(left - right) <= 1
  end

  defp split_year(whole) do
    case {Regex.run(@tagged_year, whole), Regex.run(@trailing_year, whole)} do
      {[tag, year], _trailing} ->
        {whole |> String.replace(tag, " ") |> squish(), String.to_integer(year)}

      {nil, [_all, title, digits]} ->
        year = String.to_integer(digits)
        if year <= Date.utc_today().year + 1, do: {title, year}, else: {whole, nil}

      {nil, nil} ->
        {whole, nil}
    end
  end

  defp squish(name) do
    name |> String.downcase() |> String.replace(~r/\s+/u, " ") |> String.trim()
  end
end
