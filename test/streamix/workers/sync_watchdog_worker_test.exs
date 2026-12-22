defmodule Streamix.Workers.SyncWatchdogWorkerTest do
  use Streamix.DataCase, async: true

  alias Streamix.Iptv.Provider
  alias Streamix.Repo
  alias Streamix.Workers.{SyncAnimezeyProviderWorker, SyncWatchdogWorker}
  alias Streamix.Workers.Torrent.SyncSourceWorker

  test "does not fail a torrent provider while a source job is in flight" do
    provider = torrent_provider()

    %{
      "provider_id" => provider.id,
      "source_slug" => "yts",
      "workflow_id" => Ecto.UUID.generate()
    }
    |> SyncSourceWorker.new()
    |> Oban.insert!()

    provider
    |> Ecto.Changeset.change(updated_at: stale_timestamp())
    |> Repo.update!()

    assert :ok = SyncWatchdogWorker.perform(%Oban.Job{})
    assert Repo.reload!(provider).sync_status == "syncing"
  end

  test "fails a stale torrent provider without any in-flight work" do
    provider = torrent_provider()

    provider
    |> Ecto.Changeset.change(updated_at: stale_timestamp())
    |> Repo.update!()

    assert :ok = SyncWatchdogWorker.perform(%Oban.Job{})
    assert Repo.reload!(provider).sync_status == "failed"
  end

  test "leaves an Animezey quota pause with a scheduled continuation untouched" do
    provider = animezey_provider("paused_quota")

    %{
      "provider_id" => provider.id,
      "cursor" => %{"category" => "filmes", "offset" => 100}
    }
    |> SyncAnimezeyProviderWorker.new(schedule_in: 3_600)
    |> Oban.insert!()

    assert :ok = SyncWatchdogWorker.perform(%Oban.Job{})
    assert Repo.reload!(provider).sync_status == "paused_quota"
  end

  test "fails an Animezey pause whose continuation disappeared" do
    provider = animezey_provider("paused_upstream")

    assert :ok = SyncWatchdogWorker.perform(%Oban.Job{})
    assert Repo.reload!(provider).sync_status == "failed"
  end

  defp torrent_provider do
    %Provider{}
    |> Provider.changeset(%{
      name: "Torrent Watchdog Test",
      url: "torrent://watchdog-#{System.unique_integer([:positive])}",
      provider_type: :torrent,
      is_system: true,
      visibility: :global,
      sync_status: "syncing"
    })
    |> Repo.insert!()
  end

  defp animezey_provider(status) do
    %Provider{}
    |> Provider.changeset(%{
      name: "Animezey Watchdog Test",
      url: "https://animezey.download/",
      gindex_url: "https://animezey.download/",
      provider_type: :animezey,
      is_system: true,
      visibility: :global,
      sync_status: status
    })
    |> Repo.insert!()
    |> Ecto.Changeset.change(updated_at: stale_timestamp())
    |> Repo.update!()
  end

  defp stale_timestamp do
    DateTime.utc_now()
    |> DateTime.add(-2 * 60 * 60, :second)
    |> DateTime.truncate(:second)
  end
end
