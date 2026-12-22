defmodule Streamix.Animezey do
  @moduledoc """
  Public boundary for the Animezey catalog, operator-injected sessions and
  temporary Google Drive download tickets.
  """

  alias Streamix.Animezey.{
    Client,
    Config,
    DisplayName,
    MetadataProbe,
    Pacer,
    QuotaGuard,
    RequestBudget,
    Sync,
    UrlCache
  }

  defdelegate enabled?(), to: Config
  defdelegate base_url(), to: Config
  defdelegate acquire_pacing_slot(bucket, timeout), to: Pacer, as: :acquire
  defdelegate run_with_request_budget(limit, fun, opts \\ []), to: RequestBudget, as: :run
  defdelegate sync_provider(provider, opts \\ []), to: Sync
  defdelegate health(opts \\ []), to: Client
  defdelegate list_category(slug, opts \\ []), to: Client
  defdelegate get_folder(folder_id, opts \\ []), to: Client
  defdelegate get_media(media_key, opts \\ []), to: Client
  defdelegate search(query, opts \\ []), to: Client
  defdelegate download_ticket(file_id, opts \\ []), to: Client
  defdelegate verify_turnstile(turnstile_token, opts \\ []), to: Client
  defdelegate session_status(), to: Streamix.Animezey.Session, as: :status
  defdelegate quota_status(), to: QuotaGuard, as: :status
  defdelegate seconds_until_quota_reset(), to: QuotaGuard, as: :seconds_until_reset
  defdelegate get_movie_url(movie_id), to: UrlCache
  defdelegate get_episode_url(episode_id), to: UrlCache
  defdelegate invalidate_url(movie_id), to: UrlCache, as: :invalidate
  defdelegate invalidate_episode_url(episode_id), to: UrlCache, as: :invalidate_episode
  defdelegate clear_url_cache(), to: UrlCache, as: :clear_all
  defdelegate clean_display_title(value), to: DisplayName, as: :clean_title
  defdelegate clean_episode_title(value), to: DisplayName, as: :clean_episode
  defdelegate fetch_media_tracks(type, id), to: MetadataProbe, as: :fetch

  @doc """
  Finch pool that must carry a media request to `url`, or `nil` when the URL
  is not Animezey's.

  A download ticket only works from the IP that requested it, so the media has
  to leave through the same `ANIMEZEY_PROXY` egress as the API. The pool is
  separate from the API's: a viewer holds a connection for as long as they
  watch, and that must not starve ticket requests or the sync.
  """
  @spec media_pool(String.t()) :: atom() | nil
  def media_pool(url) do
    if Config.own_url?(url), do: Streamix.AnimezeyMediaFinch
  end

  def operations_status do
    %{quota: QuotaGuard.status(), session: session_status(), endpoints: []}
  rescue
    _error -> %{quota: %{count: 0, limit: 0}, session: %{}, endpoints: []}
  end
end
