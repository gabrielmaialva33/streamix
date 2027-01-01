defmodule Streamix.Iptv.Sync.Series.UpsertTest do
  # A local HTTP server plays the panel, and the client keeps per-provider state.
  use Streamix.DataCase, async: false
  use Oban.Testing, repo: Streamix.Repo

  import Streamix.AccountsFixtures
  import Streamix.IptvFixtures

  alias Streamix.Iptv.{Episode, Provider, Season, Series, XtreamCircuitBreaker}
  alias Streamix.Iptv.Streaming.ProviderRuntime
  alias Streamix.Iptv.Sync.Series.Upsert
  alias Streamix.Workers.SyncSeriesDetailsWorker

  defmodule Panel do
    @moduledoc false
    import Plug.Conn

    def init(responses), do: responses

    def call(conn, responses) do
      params = fetch_query_params(conn).query_params
      body = Map.fetch!(responses, {params["action"], params["series_id"]})

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end
  end

  setup do
    ProviderRuntime.reset()
    XtreamCircuitBreaker.reset_all()

    on_exit(fn ->
      ProviderRuntime.reset()
      XtreamCircuitBreaker.reset_all()
    end)
  end

  test "a renumbered series keeps its episodes and has their ids refreshed" do
    provider =
      panel_provider(%{
        {"get_series", nil} => [
          %{"series_id" => 1, "name" => "Duna 2021"},
          %{"series_id" => 2, "name" => "Shrek 2001"}
        ],
        {"get_series_info", "2"} => %{
          "seasons" => [%{"season_number" => 1}],
          "episodes" => %{
            "1" => [
              %{
                "id" => "9001",
                "episode_num" => 1,
                "title" => "E1",
                "container_extension" => "mp4"
              }
            ]
          }
        }
      })

    shrek = series_content_fixture(provider, %{series_id: 1, name: "Shrek", title: "Shrek"})
    episode = episode(provider, shrek, 501)

    assert {:ok, 2} = Upsert.sync_series(provider)

    assert %{series_id: 2, name: "Shrek 2001"} = renumbered = Repo.get!(Series, shrek.id)
    assert renumbered.catalog_item_id == shrek.catalog_item_id
    assert %{name: "Duna 2021"} = Repo.get_by!(Series, provider_id: provider.id, series_id: 1)

    assert [job] = all_enqueued(worker: SyncSeriesDetailsWorker)
    assert job.args == %{"series_ids" => [shrek.id]}
    assert :ok = perform_job(SyncSeriesDetailsWorker, job.args)

    assert %{episode_id: 9001} = refreshed = Repo.get!(Episode, episode.id)
    assert refreshed.catalog_item_id == episode.catalog_item_id
  end

  test "a sync that renumbers nothing leaves the episodes alone" do
    provider = panel_provider(%{{"get_series", nil} => [%{"series_id" => 1, "name" => "Shrek"}]})
    shrek = series_content_fixture(provider, %{series_id: 1, name: "Shrek", title: "Shrek"})
    episode(provider, shrek, 501)

    assert {:ok, 1} = Upsert.sync_series(provider)
    assert all_enqueued(worker: SyncSeriesDetailsWorker) == []
  end

  defp panel_provider(responses) do
    server =
      start_supervised!(
        {Bandit, plug: {Panel, responses}, port: 0, ip: {127, 0, 0, 1}, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    user_fixture()
    |> provider_fixture()
    |> Ecto.Changeset.change(url: "http://127.0.0.1:#{port}", is_system: true)
    |> Repo.update!()
    |> then(&Repo.get!(Provider, &1.id))
  end

  defp episode(provider, series, episode_id) do
    season =
      %Season{}
      |> Season.changeset(%{season_number: 1, name: "T1", series_id: series.id})
      |> Repo.insert!()

    %Episode{}
    |> Episode.changeset(%{
      episode_id: episode_id,
      episode_num: 1,
      title: "E1",
      container_extension: "mp4",
      season_id: season.id
    })
    |> Ecto.Changeset.put_change(
      :catalog_item_id,
      catalog_item_fixture("episode", provider.id).id
    )
    |> Repo.insert!()
  end
end
