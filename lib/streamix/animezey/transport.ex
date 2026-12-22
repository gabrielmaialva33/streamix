defmodule Streamix.Animezey.Transport do
  @moduledoc false

  require Logger

  alias Streamix.Animezey.{Config, Pacer, QuotaGuard, RequestBudget, Session}

  @default_timeout :timer.seconds(30)

  @spec request(atom(), String.t(), keyword()) :: {:ok, Req.Response.t()} | {:error, term()}
  def request(method, path, opts \\ []) do
    opts = Config.request_options() |> Keyword.merge(opts)

    with :ok <- RequestBudget.consume(),
         :ok <- consume_quota(opts),
         :ok <- acquire_pacing_slot(opts),
         {:ok, session_headers, credentials} <- session_headers(opts) do
      method
      |> build_request(path, session_headers, opts)
      |> Req.request()
      |> handle_response(credentials)
    end
  end

  defp consume_quota(opts) do
    workload = Keyword.get(opts, :workload, :background)

    case Keyword.get(opts, :quota_fun, &QuotaGuard.consume/1).(workload) do
      {:error, :exhausted, count} -> {:error, {:quota_exhausted, count}}
      _allowed -> :ok
    end
  end

  defp acquire_pacing_slot(opts) do
    {pacer, timeout} =
      if Keyword.get(opts, :workload) == :playback,
        do: {&Pacer.acquire_playback/1, 2_000},
        else: {&Pacer.acquire/1, 60_000}

    case Keyword.get(opts, :pacer_fun, pacer).(timeout) do
      :ok -> :ok
      {:error, :timeout} -> {:error, {:rate_limited, 429, 1}}
    end
  end

  defp session_headers(opts) do
    if Keyword.get(opts, :auth, true),
      do: Session.headers(),
      else: {:ok, [], %{cookie: nil, token: nil, expires_at: nil}}
  end

  defp build_request(method, path, session_headers, opts) do
    base_url = Keyword.get(opts, :base_url, Config.base_url())
    headers = [{"accept", "application/json"}, {"user-agent", "Streamix/1.0"}] ++ session_headers

    [
      method: method,
      url: URI.merge(base_url <> "/", String.trim_leading(path, "/")),
      headers: headers,
      receive_timeout: Keyword.get(opts, :timeout, @default_timeout),
      redirect: false,
      retry: false,
      finch: [name: Streamix.AnimezeyFinch]
    ]
    |> maybe_put(:params, Keyword.get(opts, :params))
    |> maybe_put(:json, Keyword.get(opts, :json))
    |> maybe_put(:plug, Keyword.get(opts, :plug))
  end

  defp handle_response({:ok, %{status: 403, body: body} = response}, credentials) do
    if session_required?(body) do
      Session.invalidate(credentials)
      Logger.warning("[Animezey] injected session expired; operator renewal required")
      {:error, :session_required}
    else
      {:error, {:http_error, response.status}}
    end
  end

  defp handle_response({:ok, %{status: status} = response}, _credentials)
       when status in 200..299,
       do: {:ok, response}

  defp handle_response({:ok, %{status: status} = response}, _credentials)
       when status in [429, 503] do
    {:error, {:rate_limited, status, retry_after_seconds(response)}}
  end

  defp handle_response({:ok, %{status: status}}, _credentials),
    do: {:error, {:http_error, status}}

  defp handle_response({:error, reason}, _credentials), do: {:error, reason}

  defp session_required?(%{"code" => "SESSION_REQUIRED"}), do: true
  defp session_required?(_body), do: false

  defp retry_after_seconds(response) do
    case Req.Response.get_retry_after(response) do
      milliseconds when is_integer(milliseconds) and milliseconds >= 0 ->
        milliseconds |> ceil_div(1_000) |> max(1) |> min(3_600)

      _other ->
        60
    end
  rescue
    _error -> 60
  end

  defp ceil_div(value, divisor), do: div(value + divisor - 1, divisor)
  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)
end
