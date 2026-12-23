defmodule Streamix.Iptv.Content.AnimezeySyncItem do
  @moduledoc """
  What the Animezey sync last saw of each title in a category listing.

  Reading a title's files costs one request out of a small daily quota, while a
  listing page describes 100 titles in one. A title whose listing entry still
  has the recorded fingerprint is only marked as seen.

  `external_id` is the `stream_id` of a movie or the `series_id` of a series.
  """
  use Ecto.Schema

  import Ecto.Query, warn: false

  alias Streamix.Iptv.{Episode, Movie}
  alias Streamix.Repo

  @forget_after_days 30
  @guard_min_items 20

  schema "animezey_sync_items" do
    field :provider_id, :id
    field :category, :string
    field :media_key, :string
    field :kind, :string
    field :external_id, :integer
    field :fingerprint, :string
    field :detailed_at, :utc_datetime
    field :last_seen_at, :utc_datetime
  end

  @doc """
  Titles of `media_keys` whose files were already read, by media key.

  A title is left out when playback found one of its files missing after that
  read: its listing entry may look the same, but the files need another look.
  """
  @spec known(pos_integer(), String.t(), [String.t()]) :: %{
          String.t() => %{fingerprint: String.t(), detailed_at: DateTime.t()}
        }
  def known(provider_id, category, media_keys) do
    from(item in __MODULE__,
      as: :item,
      where:
        item.provider_id == ^provider_id and item.category == ^category and
          item.media_key in ^media_keys,
      where: not is_nil(item.fingerprint) and not is_nil(item.detailed_at),
      where: item.kind != "movie" or not exists(dead_movies()),
      where: item.kind != "series" or not exists(dead_episodes()),
      select: {item.media_key, %{fingerprint: item.fingerprint, detailed_at: item.detailed_at}}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp dead_movies do
    from(movie in Movie,
      where:
        movie.provider_id == parent_as(:item).provider_id and
          movie.stream_id == parent_as(:item).external_id and
          movie.dead_since > parent_as(:item).detailed_at,
      select: 1
    )
    |> subquery()
  end

  defp dead_episodes do
    from(episode in Episode,
      join: season in assoc(episode, :season),
      join: series in assoc(season, :series),
      where:
        series.provider_id == parent_as(:item).provider_id and
          series.series_id == parent_as(:item).external_id and
          episode.dead_since > parent_as(:item).detailed_at,
      select: 1
    )
    |> subquery()
  end

  @doc "Marks unchanged titles as still listed."
  @spec touch(pos_integer(), String.t(), [String.t()], DateTime.t()) :: :ok
  def touch(_provider_id, _category, [], _now), do: :ok

  def touch(provider_id, category, media_keys, now) do
    from(item in __MODULE__,
      where:
        item.provider_id == ^provider_id and item.category == ^category and
          item.media_key in ^media_keys
    )
    |> Repo.update_all(set: [last_seen_at: now])

    :ok
  end

  @doc """
  Records a title that was read (`fingerprint` set) or that is listed but could
  not be read (`fingerprint: nil`, so the next run tries it again).
  """
  @spec record(pos_integer(), map(), DateTime.t()) :: :ok
  def record(provider_id, attrs, now) do
    entry =
      attrs
      |> Map.take([:category, :media_key, :kind, :external_id, :fingerprint])
      |> Map.merge(%{
        provider_id: provider_id,
        detailed_at: if(attrs.fingerprint, do: now),
        last_seen_at: now
      })

    Repo.insert_all(__MODULE__, [entry],
      on_conflict: {:replace, [:kind, :external_id, :fingerprint, :detailed_at, :last_seen_at]},
      conflict_target: [:provider_id, :category, :media_key]
    )

    :ok
  end

  @doc """
  Whether every category still lists at least half of what it recently did.

  An upstream fault can answer a category with an empty page. Trusting it would
  hide that whole part of the catalog.
  """
  @spec complete?(pos_integer(), DateTime.t()) :: boolean()
  def complete?(provider_id, cutoff) do
    from(item in __MODULE__,
      where: item.provider_id == ^provider_id,
      group_by: item.category,
      select: {count(item.id), count(item.id) |> filter(item.last_seen_at >= ^cutoff)}
    )
    |> Repo.all()
    |> Enum.all?(fn {known, seen} -> known < @guard_min_items or seen * 2 >= known end)
  end

  @doc "Forgets titles that have not been listed for #{@forget_after_days} days."
  @spec forget_old(pos_integer(), DateTime.t()) :: :ok
  def forget_old(provider_id, now) do
    limit = DateTime.add(now, -@forget_after_days, :day)

    from(item in __MODULE__,
      where: item.provider_id == ^provider_id and item.last_seen_at < ^limit
    )
    |> Repo.delete_all()

    :ok
  end
end
