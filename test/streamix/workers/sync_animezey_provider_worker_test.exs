defmodule Streamix.Workers.SyncAnimezeyProviderWorkerTest do
  use Streamix.DataCase, async: false

  import Ecto.Query
  import Streamix.IptvFixtures

  alias Streamix.Animezey.Session
  alias Streamix.Providers
  alias Streamix.Workers.SyncAnimezeyProviderWorker

  setup do
    previous = Application.get_env(:streamix, :animezey_provider)
    previous_request_options = Application.get_env(:streamix, :animezey_request_options)

    Application.put_env(:streamix, :animezey_provider,
      enabled: true,
      url: "https://animezey.download",
      session_cookie: "animezey_session=test-cookie",
      session_expires_at: System.system_time(:second) + 3_600
    )

    :ok =
      Session.put(%{
        cookie: "animezey_session=test-cookie",
        token: nil,
        expires_at: System.system_time(:second) + 3_600
      })

    provider =
      global_provider_fixture(%{
        provider_type: :animezey,
        url: "https://animezey.download",
        gindex_url: "https://animezey.download"
      })

    on_exit(fn ->
      if previous do
        Application.put_env(:streamix, :animezey_provider, previous)
      else
        Application.delete_env(:streamix, :animezey_provider)
      end

      if previous_request_options do
        Application.put_env(:streamix, :animezey_request_options, previous_request_options)
      else
        Application.delete_env(:streamix, :animezey_request_options)
      end

      Session.headers()
    end)

    %{provider: provider}
  end

  test "keeps the cursor and marks the provider degraded when the session expired", %{
    provider: provider
  } do
    Application.put_env(:streamix, :animezey_request_options,
      plug: {Req.Test, __MODULE__},
      quota_fun: fn _workload -> {:ok, :ok, 1} end,
      pacer_fun: fn _timeout -> :ok end
    )

    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(403)
      |> Req.Test.json(%{
        "error" => "Sessão inválida ou expirada",
        "code" => "SESSION_REQUIRED"
      })
    end)

    cursor = %{
      "category" => "series",
      "offset" => 300,
      "started_at" => DateTime.to_iso8601(DateTime.utc_now(:second))
    }

    args = %{"provider_id" => provider.id, "cursor" => cursor}
    assert {:ok, :continued} = SyncAnimezeyProviderWorker.perform(%Oban.Job{args: args})

    continuation = Repo.one!(from(job in Oban.Job, where: job.state == "scheduled"))
    assert continuation.args["cursor"] == cursor
    assert DateTime.diff(continuation.scheduled_at, DateTime.utc_now()) > 3_000

    provider = Providers.get_provider!(provider.id)
    assert provider.health_status == :degraded
    assert provider.degraded_reason == "session_required"
    assert provider.sync_status == "session_required"
  end

  test "a fresh dispatch yields to an already scheduled continuation", %{provider: provider} do
    %{"provider_id" => provider.id, "cursor" => %{"category" => "series", "offset" => 20}}
    |> SyncAnimezeyProviderWorker.new(schedule_in: 60)
    |> Oban.insert!()

    assert :ok = SyncAnimezeyProviderWorker.perform(%Oban.Job{args: %{}})

    assert Repo.aggregate(
             from(job in Oban.Job,
               where: job.worker == "Streamix.Workers.SyncAnimezeyProviderWorker"
             ),
             :count
           ) == 1
  end

  test "schedules a continuation while the identical current job is executing", %{
    provider: provider
  } do
    Application.put_env(:streamix, :animezey_request_options,
      quota_fun: fn _workload -> {:error, :exhausted, 8_000} end,
      pacer_fun: fn _timeout -> :ok end
    )

    args = %{
      "provider_id" => provider.id,
      "cursor" => %{
        "category" => "filmes",
        "offset" => 0,
        "started_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }
    }

    current_job = args |> SyncAnimezeyProviderWorker.new() |> Oban.insert!()
    current_job = current_job |> Ecto.Changeset.change(state: "executing") |> Repo.update!()

    assert {:ok, :continued} = SyncAnimezeyProviderWorker.perform(current_job)

    continuation =
      from(job in Oban.Job,
        where: job.worker == "Streamix.Workers.SyncAnimezeyProviderWorker",
        where: job.id != ^current_job.id
      )
      |> Repo.one!()

    assert continuation.state == "scheduled"
    assert continuation.args == args
  end

  test "schedules the current cursor when the daily quota is exhausted", %{provider: provider} do
    Application.put_env(:streamix, :animezey_request_options,
      quota_fun: fn _workload -> {:error, :exhausted, 8_000} end,
      pacer_fun: fn _timeout -> :ok end
    )

    assert {:ok, :continued} = SyncAnimezeyProviderWorker.perform(%Oban.Job{args: %{}})

    job =
      from(job in Oban.Job,
        where: job.worker == "Streamix.Workers.SyncAnimezeyProviderWorker",
        order_by: [desc: job.id],
        limit: 1
      )
      |> Repo.one!()

    assert job.args["provider_id"] == provider.id
    assert job.args["cursor"]["category"] == "filmes"
    assert job.args["cursor"]["offset"] == 0
    assert is_binary(job.args["cursor"]["started_at"])
    assert job.state == "scheduled"
    assert Providers.get_provider!(provider.id).sync_status == "paused_quota"
  end
end
