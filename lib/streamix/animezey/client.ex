defmodule Streamix.Animezey.Client do
  @moduledoc false

  alias Streamix.Animezey.{Config, Session, Transport}

  @categories ~w(filmes series animes desenhos novelas)

  def categories, do: @categories

  def health(opts \\ []) do
    with {:ok, response} <- Transport.request(:get, "/api/health", auth_opts(opts)) do
      {:ok, response.body}
    end
  end

  def list_category(slug, opts \\ [])

  def list_category(slug, opts) when slug in @categories do
    params =
      [
        limit: Keyword.get(opts, :limit, 100),
        offset: Keyword.get(opts, :offset, 0),
        includeFacets: "0"
      ]
      |> maybe_put(:sort, Keyword.get(opts, :sort))

    get_json("/api/category/#{encode_segment(slug)}", Keyword.put(opts, :params, params))
  end

  def list_category(slug, _opts), do: {:error, {:unsupported_category, slug}}

  def get_folder(folder_id, opts \\ []) do
    path =
      if folder_id in [nil, "root"],
        do: "/api/folders/root",
        else: "/api/folders/#{encode_segment(folder_id)}"

    params =
      []
      |> maybe_put(:limit, Keyword.get(opts, :limit))
      |> maybe_put(:offset, Keyword.get(opts, :offset))

    get_json(path, Keyword.put(opts, :params, params))
  end

  def get_media(media_key, opts \\ []) when is_binary(media_key) and media_key != "" do
    params = [] |> maybe_put(:versionId, Keyword.get(opts, :version_id))
    get_json("/api/media/#{encode_segment(media_key)}", Keyword.put(opts, :params, params))
  end

  def search(query, opts \\ []) when is_binary(query) do
    trimmed = query |> String.trim() |> String.slice(0, 100)

    if trimmed == "" do
      {:error, :empty_search_query}
    else
      params = [q: trimmed, limit: Keyword.get(opts, :limit, 24)]
      get_json("/api/search", Keyword.put(opts, :params, params))
    end
  end

  def download_ticket(file_id, opts \\ []) when is_binary(file_id) and file_id != "" do
    json = %{fileId: file_id, inline: Keyword.get(opts, :inline, true)}
    opts = opts |> Keyword.put(:json, json) |> Keyword.put(:workload, :playback)

    with {:ok, response} <- Transport.request(:post, "/api/d/ticket", opts),
         {:ok, body} <- expect_map(response.body),
         {:ok, url} <- download_url(body),
         {:ok, expires_at} <- expires_at(body) do
      {:ok, %{url: url, expires_at: expires_at}}
    end
  end

  def verify_turnstile(turnstile_token, opts \\ [])
      when is_binary(turnstile_token) and turnstile_token != "" do
    with {:ok, challenge_response} <-
           Transport.request(:get, "/api/session/challenge", auth_opts(opts)),
         %{"challenge" => challenge} when is_binary(challenge) <- challenge_response.body,
         {:ok, verify_response} <-
           Transport.request(
             :post,
             "/api/session/verify",
             auth_opts(opts) ++ [json: %{challenge: challenge, turnstileToken: turnstile_token}]
           ),
         {:ok, credentials} <- verified_credentials(verify_response),
         :ok <- Session.put(credentials) do
      {:ok, %{expires_at: credentials.expires_at}}
    else
      %{} = _invalid_challenge -> {:error, :invalid_session_challenge}
      {:error, _reason} = error -> error
      _unexpected -> {:error, :invalid_session_response}
    end
  end

  defp get_json(path, opts) do
    case Transport.request(:get, path, opts) do
      {:ok, response} -> expect_map(response.body)
      {:error, _reason} = error -> error
    end
  end

  defp auth_opts(opts), do: opts |> Keyword.put(:auth, false) |> Keyword.delete(:json)

  defp expect_map(%{} = body), do: {:ok, body}
  defp expect_map(_body), do: {:error, :invalid_animezey_response}

  defp download_url(%{"downloadUrl" => "/" <> _rest = path}) do
    validate_download_url(
      URI.merge(Config.base_url() <> "/", String.trim_leading(path, "/"))
      |> URI.to_string()
    )
  end

  defp download_url(%{"downloadUrl" => url}) when is_binary(url), do: validate_download_url(url)
  defp download_url(_body), do: {:error, :missing_download_url}

  defp validate_download_url(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, url}

      _invalid ->
        {:error, :invalid_download_url}
    end
  end

  defp expires_at(%{"expiresAt" => unix}) when is_integer(unix) and unix > 0,
    do: {:ok, DateTime.from_unix!(unix)}

  defp expires_at(_body), do: {:error, :missing_download_expiration}

  defp verified_credentials(response) do
    token = Map.get(response.body, "token")
    expires_at = Map.get(response.body, "expiresAt")
    cookie = session_cookie(response)

    if (is_binary(token) and token != "") or is_binary(cookie) do
      {:ok, %{cookie: cookie, token: token, expires_at: expires_at}}
    else
      {:error, :missing_session_credentials}
    end
  end

  defp session_cookie(response) do
    response
    |> Req.Response.get_header("set-cookie")
    |> Enum.map(fn value -> value |> String.split(";", parts: 2) |> hd() end)
    |> case do
      [] -> nil
      cookies -> Enum.join(cookies, "; ")
    end
  end

  defp encode_segment(value), do: value |> to_string() |> URI.encode_www_form()
  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)
end
