defmodule Streamix.Animezey.Session do
  @moduledoc false

  use GenServer

  alias Streamix.Animezey.Config

  @refresh_margin_seconds 60

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec headers() :: {:ok, [{String.t(), String.t()}], map()} | {:error, :session_required}
  def headers do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :headers)
    else
      credentials = Config.credentials()
      headers_for(credentials)
    end
  end

  @spec put(map()) :: :ok | {:error, :invalid_session}
  def put(%{cookie: cookie, token: token} = credentials)
      when (is_binary(cookie) and cookie != "") or (is_binary(token) and token != "") do
    credentials = normalize_credentials(credentials)

    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:put, credentials})
    else
      {:error, :session_store_unavailable}
    end
  end

  def put(_credentials), do: {:error, :invalid_session}

  @spec invalidate(map()) :: :ok
  def invalidate(credentials) when is_map(credentials) do
    if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, {:invalidate, credentials})
    :ok
  end

  def status do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :status)
    else
      %{configured: Config.configured?(), expired: false}
    end
  end

  @impl GenServer
  def init(_opts) do
    {:ok, %{credentials: Config.credentials(), config_snapshot: Config.credentials()}}
  end

  @impl GenServer
  def handle_call(:headers, _from, state) do
    state = reload_changed_config(state)
    {result, state} = headers_for(state.credentials, state)
    {:reply, result, state}
  end

  def handle_call({:put, credentials}, _from, state) do
    state = reload_changed_config(state)
    {:reply, :ok, %{state | credentials: credentials}}
  end

  def handle_call({:invalidate, credentials}, _from, state) do
    state = reload_changed_config(state)

    credentials =
      if state.credentials == credentials,
        do: %{cookie: nil, token: nil, expires_at: nil},
        else: state.credentials

    {:reply, :ok, %{state | credentials: credentials}}
  end

  def handle_call(:status, _from, state) do
    state = reload_changed_config(state)
    configured = is_binary(state.credentials.cookie) or is_binary(state.credentials.token)
    expired = expired?(state.credentials.expires_at)
    {:reply, %{configured: configured, expired: expired}, state}
  end

  defp headers_for(credentials, state \\ nil)

  defp headers_for(%{cookie: cookie, token: token} = credentials, state) do
    if expired?(credentials.expires_at) or (is_nil(cookie) and is_nil(token)) do
      state = state && invalidate_current(state)
      result = {:error, :session_required}
      if state, do: {result, state}, else: result
    else
      headers =
        []
        |> maybe_header("cookie", cookie)
        |> maybe_header("x-session-token", token)

      result = {:ok, headers, credentials}
      if state, do: {result, state}, else: result
    end
  end

  defp invalidate_current(state) do
    %{state | credentials: %{cookie: nil, token: nil, expires_at: nil}}
  end

  defp reload_changed_config(state) do
    configured = Config.credentials()

    if configured == state.config_snapshot do
      state
    else
      %{state | credentials: configured, config_snapshot: configured}
    end
  end

  defp normalize_credentials(credentials) do
    %{
      cookie: blank_to_nil(credentials[:cookie]),
      token: blank_to_nil(credentials[:token]),
      expires_at: credentials[:expires_at]
    }
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp expired?(expires_at) when is_integer(expires_at),
    do: expires_at <= System.system_time(:second) + @refresh_margin_seconds

  defp expired?(nil), do: false
  defp expired?(_expires_at), do: true

  defp maybe_header(headers, _name, nil), do: headers
  defp maybe_header(headers, name, value), do: [{name, value} | headers]
end
