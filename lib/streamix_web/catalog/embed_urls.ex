defmodule StreamixWeb.Catalog.EmbedUrls do
  @moduledoc """
  Builds public, credential-free iframe URLs for configured embed providers.

  Movie URLs prefer the title's TMDB id and fall back to IMDb. Episode URLs use
  the series' external id, never the episode's own TMDB id.
  """

  @imdb_id_pattern ~r/\Att\d+\z/

  @spec build(map(), String.t(), map()) ::
          {:ok, String.t()}
          | {:error, :missing_external_id | :invalid_episode | :invalid_embed_url}
  def build(provider, "movie", content) do
    with {:ok, external_id} <- external_id("movie", content) do
      expand_template(provider, "movie_template", %{"id" => external_id})
    end
  end

  def build(provider, "episode", content) do
    with {:ok, external_id} <- external_id("episode", content),
         {:ok, season, episode} <- season_and_episode(content) do
      expand_template(provider, "episode_template", %{
        "id" => external_id,
        "season" => season,
        "episode" => episode
      })
    end
  end

  def build(_provider, _type, _content), do: {:error, :missing_external_id}

  @spec external_id(String.t(), map()) :: {:ok, String.t()} | {:error, :missing_external_id}
  def external_id("movie", content), do: first_external_id(content)

  def external_id("episode", %{season: %{series: series}} = episode) do
    case first_external_id(series) do
      {:ok, _external_id} = found -> found
      {:error, :missing_external_id} -> first_imdb_id(episode)
    end
  end

  def external_id(_type, _content), do: {:error, :missing_external_id}

  @spec season_and_episode(map()) ::
          {:ok, String.t(), String.t()} | {:error, :invalid_episode}
  def season_and_episode(%{season: %{season_number: season}, episode_num: episode}) do
    with {:ok, season} <- positive_integer(season),
         {:ok, episode} <- positive_integer(episode) do
      {:ok, season, episode}
    else
      :error -> {:error, :invalid_episode}
    end
  end

  def season_and_episode(_content), do: {:error, :invalid_episode}

  @spec slug(map()) :: String.t() | nil
  def slug(provider) do
    Map.get(provider, :slug) || get_in(provider.server_info || %{}, ["slug"])
  end

  @spec reference(map()) :: String.t() | nil
  def reference(provider) do
    case slug(provider) do
      slug when is_binary(slug) and slug != "" -> "embed:#{slug}"
      _missing -> nil
    end
  end

  @spec origin(String.t()) :: String.t() | nil
  def origin(stream_url) when is_binary(stream_url) do
    case URI.parse(stream_url) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) ->
        port = URI.parse(stream_url).port
        default_port = URI.default_port(scheme)

        if port in [nil, default_port],
          do: "#{scheme}://#{host}",
          else: "#{scheme}://#{host}:#{port}"

      _invalid ->
        nil
    end
  end

  def origin(_stream_url), do: nil

  defp first_external_id(content) do
    case first_tmdb_id(content) do
      {:ok, _external_id} = found -> found
      {:error, :missing_external_id} -> first_imdb_id(content)
    end
  end

  defp first_tmdb_id(content) do
    content
    |> Map.get(:tmdb_id)
    |> positive_integer()
    |> case do
      {:ok, external_id} -> {:ok, external_id}
      :error -> {:error, :missing_external_id}
    end
  end

  defp first_imdb_id(content) do
    case content |> Map.get(:imdb_id) |> to_string() do
      "" ->
        {:error, :missing_external_id}

      external_id ->
        if Regex.match?(@imdb_id_pattern, external_id),
          do: {:ok, external_id},
          else: {:error, :missing_external_id}
    end
  end

  defp positive_integer(value) when is_integer(value) and value > 0,
    do: {:ok, Integer.to_string(value)}

  defp positive_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} when integer > 0 -> {:ok, Integer.to_string(integer)}
      _invalid -> :error
    end
  end

  defp positive_integer(_value), do: :error

  defp expand_template(provider, template_key, replacements) do
    with template when is_binary(template) <- get_in(provider.server_info || %{}, [template_key]),
         origin when is_binary(origin) <- get_in(provider.server_info || %{}, ["origin"]) do
      url =
        Enum.reduce(replacements, template, fn {key, replacement}, acc ->
          String.replace(acc, "{#{key}}", replacement)
        end)

      validate_url(url, origin)
    else
      _invalid -> {:error, :invalid_embed_url}
    end
  end

  defp validate_url(url, expected_origin) do
    uri = URI.parse(url)

    if uri.scheme == "https" and is_binary(uri.host) and is_nil(uri.userinfo) and
         origin(url) == expected_origin and not String.contains?(url, ["{", "}"]) do
      {:ok, url}
    else
      {:error, :invalid_embed_url}
    end
  end
end
