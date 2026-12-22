defmodule Streamix.Queue.Publisher do
  @moduledoc false

  require Logger

  alias Streamix.Queue.{Connection, SyncTask}
  alias Streamix.SafeLog

  @exchange "streamix.sync"
  @priorities [:high, :normal, :low]

  def publish_sync_task(task, opts \\ []) do
    with {:ok, type} <- fetch_task_type(task),
         {:ok, priority} <- validate_priority(Keyword.get(opts, :priority, :normal)),
         {:ok, message_priority} <-
           validate_message_priority(Keyword.get(opts, :message_priority, 5)),
         task_id = generate_task_id(),
         {:ok, payload} <- encode_payload(task, task_id) do
      publish(type, priority, message_priority, task_id, payload)
    end
  end

  def publish_batch(tasks, opts \\ []) do
    results = Enum.map(tasks, &publish_sync_task(&1, opts))

    case summarize_results(results) do
      {:ok, summary} = result ->
        Logger.info("[Publisher] Batch published: #{summary.success} success, 0 failed")
        result

      {:error, {:batch_publish_failed, summary}} = error ->
        Logger.error(
          "[Publisher] Batch publish incomplete: #{summary.success} success, " <>
            "#{summary.failed} failed"
        )

        error
    end
  end

  defp fetch_task_type(%{type: type}), do: validate_task_type(type)
  defp fetch_task_type(%{"type" => type}), do: validate_task_type(type)
  defp fetch_task_type(_task), do: {:error, :missing_task_type}

  defp validate_task_type(type) do
    if SyncTask.supported_type?(type),
      do: {:ok, to_string(type)},
      else: {:error, {:unsupported_task_type, type}}
  end

  defp validate_priority(priority) when priority in @priorities, do: {:ok, priority}
  defp validate_priority(priority), do: {:error, {:invalid_priority, priority}}

  defp validate_message_priority(priority)
       when is_integer(priority) and priority in 0..10,
       do: {:ok, priority}

  defp validate_message_priority(priority),
    do: {:error, {:invalid_message_priority, priority}}

  defp encode_payload(task, task_id) do
    task
    |> Map.put(:enqueued_at, DateTime.utc_now() |> DateTime.to_iso8601())
    |> Map.put(:id, task_id)
    |> Jason.encode()
    |> case do
      {:ok, payload} -> {:ok, payload}
      {:error, _reason} -> {:error, :invalid_task_payload}
    end
  end

  defp publish(type, priority, message_priority, task_id, payload) do
    routing_key = "sync.#{priority}.#{type}"

    publish_options = [
      persistent: true,
      priority: message_priority,
      content_type: "application/json",
      timestamp: :os.system_time(:second)
    ]

    case Connection.get_channel() do
      nil ->
        Logger.error("[Publisher] No RabbitMQ channel available")
        {:error, :no_connection}

      channel ->
        case AMQP.Basic.publish(channel, @exchange, routing_key, payload, publish_options) do
          :ok ->
            Logger.debug("[Publisher] Published task: #{routing_key}")
            {:ok, task_id}

          error ->
            Logger.error("[Publisher] Failed to publish", reason: SafeLog.redact_inspect(error))
            error
        end
    end
  end

  defp summarize_results(results) do
    successes = Enum.count(results, &match?({:ok, _}, &1))
    errors = for {:error, reason} <- results, do: reason
    summary = %{success: successes, failed: length(errors)}

    if errors == [] do
      {:ok, summary}
    else
      {:error, {:batch_publish_failed, Map.put(summary, :reasons, Enum.take(errors, 5))}}
    end
  end

  defp generate_task_id do
    :crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false)
  end
end
