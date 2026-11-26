defmodule Streamix.Security.HttpPools do
  @moduledoc "Supervised, bounded HTTP/1 pools for authorized numeric destinations."
  use Supervisor

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [
      {Finch, name: Streamix.PinnedFinch},
      {DynamicSupervisor, strategy: :one_for_one, name: Streamix.PinnedPoolSupervisor},
      Streamix.Security.HttpPoolManager
    ]

    Supervisor.init(children, strategy: :one_for_all)
  end
end
