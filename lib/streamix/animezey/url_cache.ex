defmodule Streamix.Animezey.UrlCache do
  @moduledoc false

  use GenServer

  require Logger

  alias Streamix.Animezey.Client
  alias Streamix.{Playback, Providers, SafeLog}

  @refresh_margin_seconds 60
  @resolve_timeout :timer.seconds(40)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def get_movie_url(movie_id), do: fetch(:movie, movie_id)
  def get_episode_url(episode_id), do: fetch(:episode, episode_id)
  def invalidate(content_id), do: GenServer.cast(__MODULE__, {:invalidate, {:movie, content_id}})

  def invalidate_episode(content_id),
    do: GenServer.cast(__MODULE__, {:invalidate, {:episode, content_id}})

  def clear_all, do: GenServer.cast(__MODULE__, :clear_all)

  @impl GenServer
  def init(_opts), do: {:ok, %{}}

  @impl GenServer
  def handle_call({:fetch, type, id}, _from, state) do
    key = {type, id}

    case fresh_entry(state, key) do
      {:ok, _url} = fresh ->
        {:reply, fresh, state}

      :miss ->
        case resolve(type, id) do
          {:ok, url, expires_at} ->
            {:reply, {:ok, url}, put_in(state, [key], {url, expires_at})}

          {:error, _reason} = error ->
            {:reply, error, Map.delete(state, key)}
        end
    end
  end

  @impl GenServer
  def handle_cast({:invalidate, key}, state), do: {:noreply, Map.delete(state, key)}
  def handle_cast(:clear_all, _state), do: {:noreply, %{}}

  defp fetch(type, id) do
    GenServer.call(__MODULE__, {:fetch, type, id}, @resolve_timeout)
  end

  defp fresh_entry(state, key) do
    case Map.get(state, key) do
      {url, %DateTime{} = expires_at} ->
        if DateTime.diff(expires_at, DateTime.utc_now(), :second) > @refresh_margin_seconds,
          do: {:ok, url},
          else: :miss

      _missing ->
        :miss
    end
  end

  defp resolve(type, id) do
    with {:ok, source} <- Playback.get_animezey_stream_source(type, id),
         {:ok, ticket} <- cached_or_new_ticket(source) do
      persist_cache(type, id, ticket)
      {:ok, ticket.url, ticket.expires_at}
    else
      {:error, :session_required} = error ->
        Providers.mark_animezey_degraded(:session_required)
        error

      {:error, reason} = error ->
        Logger.warning("[Animezey] download ticket resolution failed",
          content_ref: SafeLog.content_ref({type, id}),
          reason: SafeLog.redact_inspect(reason)
        )

        error
    end
  end

  defp cached_or_new_ticket(%{cached_url: url, cached_until: %DateTime{} = expires_at} = source)
       when is_binary(url) and url != "" do
    if DateTime.diff(expires_at, DateTime.utc_now(), :second) > @refresh_margin_seconds do
      {:ok, %{url: url, expires_at: expires_at}}
    else
      download_ticket(source)
    end
  end

  defp cached_or_new_ticket(source), do: download_ticket(source)

  defp download_ticket(source) do
    Client.download_ticket(source.path, base_url: source.base_url)
  end

  defp persist_cache(type, id, ticket) do
    case Playback.put_animezey_stream_cache(type, id, ticket.url, ticket.expires_at) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("[Animezey] download ticket cache persistence failed",
          content_ref: SafeLog.content_ref({type, id}),
          reason: SafeLog.redact_inspect(reason)
        )
    end
  end
end
