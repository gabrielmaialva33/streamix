defmodule Streamix.Animezey.Sync do
  @moduledoc false

  alias Streamix.Animezey.{Client, Sync.Normalizer}
  alias Streamix.{Catalog, Providers}

  @empty_stats %{movies_count: 0, series_count: 0, animes_count: 0, episodes_count: 0}

  def sync_provider(provider, opts \\ []) do
    with {:ok, source} <- Providers.animezey_sync_source(provider),
         :ok <- Providers.update_animezey_sync(source.provider_id, %{sync_status: "syncing"}) do
      client = Keyword.get(opts, :client, Client)
      cursor = normalize_cursor(Keyword.get(opts, :cursor))
      source = Map.put(source, :sync_started_at, cursor["started_at"])

      sync_categories(source, client, cursor, @empty_stats, opts)
    end
  end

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
    request_opts = request_opts(source, opts) ++ [limit: page_size(opts), offset: offset]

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
    items
    |> Enum.map(& &1["media"])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1["mediaKey"])
    |> Enum.reduce_while({:ok, stats}, fn media, {:ok, acc} ->
      media_key = media["mediaKey"]

      case sync_media(source, client, cursor, media_key, acc, opts) do
        {:ok, next_acc} -> {:cont, {:ok, next_acc}}
        other -> {:halt, other}
      end
    end)
  end

  defp sync_media(source, client, cursor, media_key, stats, opts)
       when is_binary(media_key) and media_key != "" do
    now = DateTime.utc_now(:second)

    case client.get_media(media_key, request_opts(source, opts)) do
      {:ok, detail} ->
        if cursor["category"] == "filmes" do
          upsert_movie(source, detail, now, stats)
        else
          upsert_series(source, cursor["category"], detail, now, stats)
        end

      {:error, reason} ->
        pause_or_error(cursor, reason)
    end
  end

  defp sync_media(_source, _client, _cursor, _media_key, stats, _opts), do: {:ok, stats}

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
      "started_at" => DateTime.utc_now(:second) |> DateTime.to_iso8601()
    }
  end

  defp pause_or_error(cursor, {:slice_exhausted, _count} = reason),
    do: {:pause, cursor, reason}

  defp pause_or_error(cursor, {:quota_exhausted, _count} = reason),
    do: {:pause, cursor, reason}

  defp pause_or_error(cursor, {:rate_limited, _status, _retry_after} = reason),
    do: {:pause, cursor, reason}

  defp pause_or_error(_cursor, reason), do: {:error, reason}

  defp request_opts(source, opts) do
    opts
    |> Keyword.take([:plug, :quota_fun, :pacer_fun, :timeout])
    |> Keyword.put(:base_url, source.base_url)
  end

  defp page_size(opts), do: opts |> Keyword.get(:limit, 100) |> min(500) |> max(1)
end
