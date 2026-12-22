defmodule Streamix.Iptv.AnimezeyProvider do
  @moduledoc false

  import Ecto.Query

  alias Streamix.Animezey
  alias Streamix.Iptv.Provider
  alias Streamix.Repo

  defdelegate enabled?(), to: Animezey

  def get do
    Provider
    |> where(is_system: true, visibility: :global, provider_type: :animezey)
    |> order_by(desc: :inserted_at, desc: :id)
    |> Repo.one()
  end

  def ensure_exists do
    if Animezey.enabled?() do
      attrs = %{
        name: "Animezey",
        url: Animezey.base_url(),
        gindex_url: Animezey.base_url(),
        provider_type: :animezey,
        is_system: true,
        visibility: :global,
        is_active: true
      }

      case get() do
        nil ->
          %Provider{}
          |> Provider.changeset(attrs)
          |> Repo.insert()

        provider ->
          provider |> Provider.changeset(attrs) |> Repo.update()
      end
    else
      {:ok, :disabled}
    end
  end

  def mark_degraded(reason) when is_atom(reason) or is_binary(reason) do
    now = DateTime.utc_now(:second)

    case Repo.get_by(Provider, provider_type: :animezey, is_system: true) do
      nil ->
        :unchanged

      provider ->
        provider
        |> Ecto.Changeset.change(
          health_status: :degraded,
          degraded_at: now,
          degraded_reason: to_string(reason),
          updated_at: now
        )
        |> Repo.update()
    end
  end

  def mark_healthy do
    case Repo.get_by(Provider, provider_type: :animezey, is_system: true) do
      nil ->
        :unchanged

      provider ->
        provider
        |> Ecto.Changeset.change(
          health_status: :healthy,
          degraded_at: nil,
          degraded_reason: nil,
          updated_at: DateTime.utc_now(:second)
        )
        |> Repo.update()
    end
  end
end
