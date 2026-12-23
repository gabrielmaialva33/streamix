defmodule Streamix.Animezey.Sync do
  @moduledoc false

  alias Streamix.Animezey.{Client, Sync.Normalizer}
  alias Streamix.{Catalog, Providers, SafeLog}

  require Logger

  # Animezey answers 400 to a larger page.
  @max_page_size 100
  @refresh_days 30
  @refresh_spread_days 30
  @max_consecutive_failures 25

  @empty_stats %{
    movies_count: 0,
    series_count: 0,
    animes_count: 0,
    episodes_count: 0,
    unchanged_count: 0,
    failed_count: 0,
    consecutive_failures: 0
  }

  def sync_provider(provider, opts \\ []) do
    with {:ok, source} <- Providers.animezey_sync_source(provider),
         :ok <- Providers.update_animezey_sync(source.provider_id, %{sync_status: "syncing"}) do
      client = Keyword.get(opts, :client, Client)
      cursor = normalize_cursor(Keyword.get(opts, :cursor))
      source = Map.put(source, :sync_started_at, cursor["started_at"])

      sync_categories(source, client, cursor, @empty_stats, opts)
    end
  end

  @doc """
  Reads one title again for a viewer whose file answered not found.

  Returns the file a movie now plays from, or `nil` for a series, whose episodes
  are updated in place.
  """
  @spec refresh_title(map(), keyword()) :: {:ok, String.t() | nil} | {:error, term()}
  def refresh_title(title, opts \\ [])
  def refresh_title(%{media_keys: []}, _opts), do: {:error, :unknown_title}

  def refresh_title(%{media_keys: [media_key | other_keys]} = title, opts) do
    now = DateTime.utc_now(:second)
    entry = %{kind: title.kind, category: nil}

    with {:ok, detail} <- Client.get_media(media_key, Keyword.put(opts, :workload, :playback)),
         {:ok, stats} <- ingest(title, entry, detail, now, @empty_stats),
         true <- stats.movies_count + stats.series_count > 0 do
      {:ok, movie_file(title.kind, detail, now)}
    else
      result when result in [false, {:error, {:http_error, 404}}] ->
        case other_keys do
          [] -> {:error, {:http_error, 404}}
          _keys -> refresh_title(%{title | media_keys: other_keys}, opts)
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp movie_file("movie", detail, now) do
    {:ok, attrs} = Normalizer.movie(detail, now)
    attrs.gindex_path
  end

  defp movie_file(_kind, _detail, _now), do: nil

  defp sync_categories(source, _client, nil, stats, _opts) do
    now = DateTime.utc_now(:second)

    attrs = %{
      sync_status: "completed",
      vod_synced_at: now,
      series_synced_at: now
    }

    with {:ok, _stale} <-
           Catalog.mark_animezey_stale(source.provider_id, source.sync_started_at),
         {:ok, _provider} <- Providers.refresh_animezey_counts(source.provider_id, attrs) do
      {:ok, stats}
    end
  end

  defp sync_categories(source, client, cursor, stats, opts) do
    %{"category" => category, "offset" => offset} = cursor

    request_opts =
      request_opts(source, opts) ++ [limit: page_size(opts), offset: offset, sort: cursor["sort"]]

    case client.list_category(category, request_opts) do
      {:ok, %{"items" => items} = page} when is_list(items) ->
        case sync_items(source, client, cursor, items, stats, opts) do
          {:ok, next_stats} ->
            next_cursor = next_cursor(cursor, items, page)
            sync_categories(source, client, next_cursor, next_stats, opts)

          other ->
            other
        end

      {:ok, _invalid_page} ->
        {:error, :invalid_category_response}

      {:error, reason} ->
        pause_or_error(cursor, reason)
    end
  end

  defp sync_items(source, client, cursor, items, stats, opts) do
    category = cursor["category"]

    entries =
      items
      |> Enum.filter(&valid_media?(&1["media"]))
      |> Enum.uniq_by(& &1["media"]["mediaKey"])
      |> Enum.map(&entry(&1, category))

    known =
      Catalog.known_animezey_items(
        source.provider_id,
        category,
        Enum.map(entries, & &1.media_key)
      )

    {unchanged, pending} = Enum.split_with(entries, &unchanged?(&1, known[&1.media_key]))

    Catalog.touch_animezey_items(
      source.provider_id,
      category,
      Enum.map(unchanged, & &1.media_key),
      DateTime.utc_now(:second)
    )

    stats = %{stats | unchanged_count: stats.unchanged_count + length(unchanged)}

    Enum.reduce_while(pending, {:ok, stats}, fn entry, {:ok, acc} ->
      case sync_media(source, client, cursor, entry, acc, opts) do
        {:ok, next_acc} -> {:cont, {:ok, next_acc}}
        other -> {:halt, other}
      end
    end)
  end

  defp valid_media?(%{"mediaKey" => key}), do: is_binary(key) and key != ""
  defp valid_media?(_media), do: false

  defp entry(%{"media" => media} = item, category) do
    kind = kind(media, category)

    %{
      category: category,
      media_key: media["mediaKey"],
      kind: kind,
      external_id: Normalizer.media_id(media, kind),
      fingerprint: fingerprint(item)
    }
  end

  # "Filmes" also lists series that have a file in a movie folder. TMDB numbers
  # movies and series separately, so storing one as the other would give it
  # another title's identity.
  defp kind(%{"mediaType" => "movie"}, _category), do: "movie"
  defp kind(%{"mediaType" => type}, _category) when type in ["tv", "anime"], do: "series"
  defp kind(_media, "filmes"), do: "movie"
  defp kind(_media, _category), do: "series"

  # Everything in a listing entry that moves when the title's files do, plus
  # the title and poster shown for it. Fields that change on their own, such as
  # the rating, are left to the periodic refresh.
  defp fingerprint(%{"media" => media} = item) do
    [
      item["id"],
      item["availableFilesCount"],
      item["addedAt"],
      item["modifiedTime"],
      media["titlePt"],
      media["posterPath"]
    ]
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp unchanged?(_entry, nil), do: false

  defp unchanged?(entry, %{fingerprint: fingerprint, detailed_at: detailed_at}) do
    entry.fingerprint == fingerprint and
      DateTime.diff(DateTime.utc_now(), detailed_at, :day) < refresh_after_days(entry.media_key)
  end

  # A file replaced in place may not show in the listing, so every title is read
  # again eventually. The spread keeps one large sync from coming due at once.
  defp refresh_after_days(media_key),
    do: @refresh_days + :erlang.phash2(media_key, @refresh_spread_days)

  defp sync_media(source, client, cursor, entry, stats, opts) do
    now = DateTime.utc_now(:second)

    with {:ok, detail} <- client.get_media(entry.media_key, request_opts(source, opts)),
         {:ok, next_stats} <- ingest(source, entry, detail, now, stats) do
      Catalog.record_animezey_item(source.provider_id, read_entry(entry, detail), now)
      {:ok, %{next_stats | consecutive_failures: 0}}
    else
      {:error, reason} ->
        if pause?(reason),
          do: {:pause, cursor, reason},
          else: skip_media(source, cursor, entry, reason, now, stats)
    end
  end

  defp read_entry(entry, %{"media" => media} = detail) do
    %{
      entry
      | external_id: Normalizer.media_id(media, entry.kind),
        fingerprint: if(Normalizer.complete?(detail), do: entry.fingerprint)
    }
  end

  defp read_entry(entry, _detail), do: %{entry | fingerprint: nil}

  # One unreadable title must not stop the catalog behind it. It counts as
  # listed, so it stays visible, and the next run tries it again.
  defp skip_media(source, cursor, entry, reason, now, stats) do
    Logger.warning("[Animezey] title skipped", reason: SafeLog.redact_inspect(reason))
    Catalog.record_animezey_item(source.provider_id, %{entry | fingerprint: nil}, now)

    failures = stats.consecutive_failures + 1

    if failures >= @max_consecutive_failures do
      {:pause, cursor, {:upstream_unavailable, reason}}
    else
      {:ok, %{stats | failed_count: stats.failed_count + 1, consecutive_failures: failures}}
    end
  end

  defp ingest(source, entry, detail, now, stats) do
    if entry.kind == "movie",
      do: upsert_movie(source, detail, now, stats),
      else: upsert_series(source, entry.category, detail, now, stats)
  rescue
    error in [Ecto.InvalidChangesetError, Ecto.ConstraintError, Postgrex.Error] ->
      {:error, error}
  end

  defp upsert_movie(source, detail, now, stats) do
    case Normalizer.movie(detail, now) do
      {:ok, attrs} ->
        case Catalog.upsert_animezey_movies(source.provider_id, [attrs], now) do
          {:ok, count} -> {:ok, %{stats | movies_count: stats.movies_count + count}}
          {:error, reason} -> {:error, reason}
        end

      {:error, :no_playable_files} ->
        {:ok, stats}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp upsert_series(source, category, detail, now, stats) do
    case Normalizer.series(detail, now) do
      {:ok, content} ->
        case Catalog.upsert_animezey_series(source.provider_id, content, now) do
          {:ok, episodes} ->
            {:ok,
             %{
               stats
               | series_count: stats.series_count + 1,
                 animes_count: stats.animes_count + if(category == "animes", do: 1, else: 0),
                 episodes_count: stats.episodes_count + episodes
             }}

          {:error, reason} ->
            {:error, reason}
        end

      {:error, :no_episode_files} ->
        {:ok, stats}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp next_cursor(cursor, items, page) do
    category = cursor["category"]

    if page["hasMore"] == true and items != [] do
      %{cursor | "offset" => cursor["offset"] + length(items)}
    else
      case next_category(category) do
        nil -> nil
        next -> %{cursor | "category" => next, "offset" => 0}
      end
    end
  end

  defp next_category(category) do
    Client.categories()
    |> Enum.drop_while(&(&1 != category))
    |> Enum.at(1)
  end

  defp normalize_cursor(nil), do: new_cursor()

  defp normalize_cursor(%{"category" => category, "offset" => offset} = cursor)
       when category in ["filmes", "series", "animes", "desenhos", "novelas"] and
              is_integer(offset) and offset >= 0 do
    Map.put_new(cursor, "started_at", DateTime.utc_now(:second) |> DateTime.to_iso8601())
  end

  defp normalize_cursor(%{category: category, offset: offset} = cursor) do
    cursor = Map.new(cursor, fn {key, value} -> {to_string(key), value} end)

    normalize_cursor(%{
      cursor
      | "category" => to_string(category),
        "offset" => offset
    })
  end

  defp normalize_cursor(_invalid), do: new_cursor()

  defp new_cursor do
    %{
      "category" => hd(Client.categories()),
      "offset" => 0,
      # New titles come first, and unlike the default order by popularity it
      # does not reshuffle while the pages are read.
      "sort" => "recent",
      "started_at" => DateTime.utc_now(:second) |> DateTime.to_iso8601()
    }
  end

  # Without a page there is nothing to skip to, so any failure that can pass
  # keeps the cursor instead of using up the job's attempts and losing it.
  defp pause_or_error(cursor, reason) do
    cond do
      pause?(reason) -> {:pause, cursor, reason}
      transient?(reason) -> {:pause, cursor, {:upstream_unavailable, reason}}
      true -> {:error, reason}
    end
  end

  defp pause?(:session_required), do: true
  defp pause?({:slice_exhausted, _count}), do: true
  defp pause?({:quota_exhausted, _count}), do: true
  defp pause?({:rate_limited, _status, _retry_after}), do: true
  defp pause?(_reason), do: false

  defp transient?({:http_error, status}), do: status >= 500
  defp transient?(%{__exception__: true}), do: true
  defp transient?(_reason), do: false

  defp request_opts(source, opts) do
    opts
    |> Keyword.take([:plug, :quota_fun, :pacer_fun, :timeout])
    |> Keyword.put(:base_url, source.base_url)
  end

  defp page_size(opts),
    do: opts |> Keyword.get(:limit, @max_page_size) |> min(@max_page_size) |> max(1)
end
