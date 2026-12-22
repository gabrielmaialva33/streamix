defmodule Streamix.Queue do
  @moduledoc """
  Queue system for distributed sync workers using RabbitMQ and Broadway.

  Typed provider entrypoints fall back to Oban when RabbitMQ is disabled.
  Animezey always uses its sequential Oban worker so catalog pacing and cursor
  resumption do not depend on the optional distributed transport.
  """

  require Logger

  alias Streamix.Queue.Publisher
  alias Streamix.Workers.{SyncAnimezeyProviderWorker, SyncProviderWorker}

  def enabled? do
    Application.get_env(:streamix, :rabbitmq, [])
    |> Keyword.get(:enabled, false)
  end

  def enqueue_animezey_sync(provider) do
    Logger.info("[Queue] Enqueueing Animezey sync for provider #{provider.id} via Oban")

    %{provider_id: provider.id}
    |> SyncAnimezeyProviderWorker.new()
    |> Oban.insert()
  end

  def enqueue(type, payload, opts \\ []) do
    task = payload |> Map.delete("type") |> Map.put(:type, type)
    enqueue_sync(task, opts)
  end

  def enqueue_sync(task, opts \\ []) when is_map(task) do
    if enabled?(),
      do: Publisher.publish_sync_task(task, opts),
      else: {:error, :rabbitmq_disabled}
  end

  def enqueue_iptv_sync(provider) do
    if enabled?(),
      do: enqueue_iptv_via_rabbitmq(provider),
      else: enqueue_iptv_via_oban(provider)
  end

  defp enqueue_iptv_via_rabbitmq(provider) do
    Logger.info("[Queue] Enqueueing IPTV sync for provider #{provider.id} via RabbitMQ")

    tasks = [
      %{type: "iptv_categories", provider_id: provider.id},
      %{type: "iptv_live", provider_id: provider.id},
      %{type: "iptv_movies", provider_id: provider.id},
      %{type: "iptv_series", provider_id: provider.id}
    ]

    case Publisher.publish_batch(tasks, priority: :normal) do
      {:ok, %{success: count}} -> {:ok, count}
      {:error, _reason} = error -> error
    end
  end

  defp enqueue_iptv_via_oban(provider) do
    Logger.info("[Queue] Enqueueing IPTV sync for provider #{provider.id} via Oban")

    %{provider_id: provider.id}
    |> SyncProviderWorker.new()
    |> Oban.insert()
  end
end
