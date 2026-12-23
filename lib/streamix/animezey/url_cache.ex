defmodule Streamix.Animezey.UrlCache do
  @moduledoc false

  use GenServer

  require Logger

  alias Streamix.Animezey.{Client, Sync}
  alias Streamix.{Playback, Providers, SafeLog}

  @refresh_margin_seconds 60
  @resolve_timeout :timer.seconds(40)

  # A player asks for a missing file again and again; each ask would spend a
  # request of the quota reserved for playback.
  @missing_seconds 60
  @missing {:http_error, 404}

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

      {:error, _reason} = missing ->
        {:reply, missing, state}

      :miss ->
        case resolve(type, id) do
          {:ok, url, expires_at} ->
            {:reply, {:ok, url}, put_in(state, [key], {url, expires_at})}

          {:error, @missing} = error ->
            until = DateTime.add(DateTime.utc_now(), @missing_seconds, :second)
            {:reply, error, Map.put(state, key, {:missing, until})}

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
      {:missing, until} ->
        if DateTime.after?(until, DateTime.utc_now()), do: {:error, @missing}, else: :miss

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
         {:ok, ticket} <- ticket(type, id, source) do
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

  # File ids change when Animezey rebuilds its catalog, and rows from before the
  # current API still hold a path. Reading the title again finds the new id and
  # repairs every other episode of the series with it.
  defp ticket(type, id, source) do
    with {:error, @missing} <- cached_or_new_ticket(source),
         {:error, @missing} = error <- repaired_ticket(type, id, source) do
      record_missing(type, id)
      error
    end
  end

  defp repaired_ticket(type, id, source) do
    with {:ok, title} <- Playback.get_animezey_title(type, id),
         {:ok, movie_file} <- Sync.refresh_title(title, base_url: source.base_url),
         {:ok, current} <- Playback.get_animezey_stream_source(type, id),
         path when path != source.path <- movie_file || current.path do
      download_ticket(%{source | path: path})
    else
      {:error, reason} when reason not in [:unknown_title, :not_found] -> {:error, reason}
      _nothing_newer -> {:error, @missing}
    end
  end

  defp record_missing(type, id) do
    with {:ok, %{provider_id: provider_id}} <- Playback.get_animezey_title(type, id) do
      Playback.record_vod_failure(type, id, provider_id, @missing)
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
