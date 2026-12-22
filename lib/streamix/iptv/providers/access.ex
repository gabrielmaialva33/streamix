defmodule Streamix.Iptv.Access do
  alias Streamix.Iptv.Content.VodAvailability

  @moduledoc """
  Helpers for content access control queries.

  Provides reusable query builders for the three access patterns:
  - User-scoped: Only content from user's own providers
  - Playable: Content from user's providers OR public/global providers
  - Public: Content from public/global providers only (for guests)

  This module eliminates duplication across channels, movies, series, and episodes.

  Listing builders (`visible_to_user/2`, `public_providers/1`) only return
  content from providers that are `browsable/2`. A degraded provider's catalog
  stays browsable so users see the existing titles and get explicit playback
  errors instead of the catalog vanishing. Single-item lookups (`playable/3`,
  `public_only/2`) check the operator switch only.
  """

  import Ecto.Query, warn: false

  alias Streamix.Iptv.Provider

  @doc """
  Builds a query for content owned by a specific user.
  Joins with provider and filters by user_id.

  ## Example

      LiveChannel
      |> Access.user_scoped(user_id, channel_id)
      |> Repo.one()
  """
  @spec user_scoped(Ecto.Queryable.t(), integer(), integer()) :: Ecto.Query.t()
  def user_scoped(schema, user_id, content_id) do
    schema
    |> join(:inner, [c], p in Provider, on: c.provider_id == p.id)
    |> where([c, p], c.id == ^content_id and p.user_id == ^user_id)
    |> where([_c, p], p.is_active == true)
  end

  @doc """
  Builds a query for content playable by a user.
  Includes content from: user's providers OR public/global providers.

  ## Example

      Movie
      |> Access.playable(user_id, movie_id)
      |> preload(:provider)
      |> Repo.one()
  """
  @spec playable(Ecto.Queryable.t(), integer(), integer()) :: Ecto.Query.t()
  def playable(schema, user_id, content_id) do
    schema
    |> join(:inner, [c], p in Provider, on: c.provider_id == p.id)
    |> where([c, _p], c.id == ^content_id)
    |> where([c, p], p.visibility in [:global, :public] or p.user_id == ^user_id)
    |> where([_c, p], p.is_active == true)
  end

  @doc """
  Builds a query for publicly accessible content.
  Only includes content from public/global providers (for guests).

  ## Example

      Series
      |> Access.public_only(series_id)
      |> preload(:provider)
      |> Repo.one()
  """
  @spec public_only(Ecto.Queryable.t(), integer()) :: Ecto.Query.t()
  def public_only(schema, content_id) do
    schema
    |> join(:inner, [c], p in Provider, on: c.provider_id == p.id)
    |> where([c, _p], c.id == ^content_id)
    |> where([c, p], p.visibility in [:global, :public])
    |> where([_c, p], p.is_active == true)
  end

  @doc """
  Adds provider preload to a query.
  """
  @spec with_provider(Ecto.Query.t()) :: Ecto.Query.t()
  def with_provider(query) do
    preload(query, :provider)
  end

  @doc """
  Filters query to only active providers.
  """
  @spec active_only(Ecto.Query.t()) :: Ecto.Query.t()
  def active_only(query) do
    where(query, [_c, p], p.is_active == true)
  end

  @doc """
  Builds a base query for listing content from visible providers.
  Used for search and listing operations.

  A `nil` user is an anonymous viewer (an API-key integration without a
  session), so only public/global providers are visible — the same scope as
  `public_providers/1`.

  ## Example

      Movie
      |> Access.visible_to_user(user_id)
      |> where([m, _p], ilike(m.name, ^"%query%"))
      |> Repo.all()
  """
  @spec visible_to_user(Ecto.Queryable.t(), integer() | nil) :: Ecto.Query.t()
  def visible_to_user(schema, nil), do: public_providers(schema)

  def visible_to_user(schema, user_id) do
    schema
    |> join(:inner, [c], p in Provider, as: :provider, on: c.provider_id == p.id)
    |> where([c, p], p.visibility in [:global, :public] or p.user_id == ^user_id)
    |> browsable(:provider)
  end

  @doc """
  Builds a base query for alternative copies of a title.

  Same scope as `visible_to_user/2`, minus degraded providers: their titles
  stay browsable, but the stream-token resolver refuses to play them, so they
  are never offered as a source to switch to.
  """
  @spec alternatives_for_user(Ecto.Queryable.t(), integer() | nil) :: Ecto.Query.t()
  def alternatives_for_user(schema, user_id) do
    schema
    |> visible_to_user(user_id)
    |> where([provider: p], p.health_status == :healthy)
  end

  @doc """
  Builds a base query for listing content from public providers only.
  Used for guest search and listing operations.

  ## Example

      LiveChannel
      |> Access.public_providers()
      |> where([c, _p], ilike(c.name, ^"%query%"))
      |> Repo.all()
  """
  @spec public_providers(Ecto.Queryable.t()) :: Ecto.Query.t()
  def public_providers(schema) do
    schema
    |> join(:inner, [c], p in Provider, as: :provider, on: c.provider_id == p.id)
    |> where([c, p], p.visibility in [:global, :public])
    |> browsable(:provider)
  end

  @doc """
  Restricts `query` to providers whose catalog may be offered for browsing.

  This is the single definition of "listable provider" for catalog queries.
  Only the operator switch `is_active` gates browsing — a provider disabled
  by an operator stays hidden, but automated health changes (`:degraded`) do
  not remove content from listings. Degraded providers are still browsable so
  their catalog remains visible; playback attempts fail with an explicit
  `:provider_degraded` error at the stream-token resolver level instead of
  the titles silently vanishing.

  ## Example

      from(movie in Movie,
        join: provider in Provider,
        as: :provider,
        on: provider.id == movie.provider_id
      )
      |> Access.browsable(:provider)
  """
  @spec browsable(Ecto.Queryable.t(), atom()) :: Ecto.Query.t()
  def browsable(query, binding) when is_atom(binding) do
    query
    |> VodAvailability.exclude_dead()
    |> where([{^binding, p}], p.is_active == true)
  end
end
