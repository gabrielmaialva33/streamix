defmodule Streamix.Queue.PublisherTest do
  use ExUnit.Case, async: true

  alias Streamix.Queue.Publisher

  test "validates task type and priorities before touching RabbitMQ" do
    assert {:error, {:unsupported_task_type, :unknown}} =
             Publisher.publish_sync_task(%{type: :unknown})

    assert {:error, {:invalid_priority, :urgent}} =
             Publisher.publish_sync_task(%{type: :iptv_movies}, priority: :urgent)

    assert {:error, {:invalid_message_priority, 11}} =
             Publisher.publish_sync_task(%{type: :iptv_movies}, message_priority: 11)
  end

  test "returns an encoding error instead of raising for an invalid payload" do
    assert {:error, :invalid_task_payload} =
             Publisher.publish_sync_task(%{
               type: :iptv_movies,
               provider_id: 7,
               invalid_value: self()
             })
  end

  test "reports batch failures instead of returning a false success" do
    tasks = [%{type: :unknown_a}, %{type: :unknown_b}]

    assert {:error,
            {:batch_publish_failed,
             %{
               success: 0,
               failed: 2,
               reasons: [
                 {:unsupported_task_type, :unknown_a},
                 {:unsupported_task_type, :unknown_b}
               ]
             }}} = Publisher.publish_batch(tasks)
  end
end
