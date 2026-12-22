defmodule Streamix.OperationalHealthTest do
  use Streamix.DataCase, async: false

  alias Streamix.Animezey.{QuotaGuard, Session}
  alias Streamix.OperationalHealth

  @version Path.expand("../../VERSION", __DIR__) |> File.read!() |> String.trim()

  import Streamix.IptvFixtures

  test "reports failed public provider syncs as degraded without failing readiness" do
    global_provider_fixture(%{sync_status: "failed"})

    snapshot = OperationalHealth.snapshot()

    assert snapshot.status == :degraded
    assert snapshot.checks.database.status == :ok
    assert is_binary(snapshot.checks.database.migration)
    assert snapshot.checks.redis.status == :ok
    assert snapshot.checks.providers.status == :degraded
    assert snapshot.checks.providers.counts["failed"] == 1
    assert snapshot.checks.semantic_search.status == :disabled
    assert snapshot.checks.torrent.status == :disabled
    assert snapshot.checks.embedplay.status == :disabled
    assert snapshot.release.version == @version
    assert is_binary(snapshot.release.revision)
    assert is_binary(snapshot.release.asset_version)
  end

  test "reports degraded Embedplay resolution without failing readiness" do
    original = Application.get_env(:streamix, :embedplay, [])
    Application.put_env(:streamix, :embedplay, enabled: true)
    on_exit(fn -> Application.put_env(:streamix, :embedplay, original) end)
    {:ok, _provider} = Streamix.Providers.ensure_embedplay_provider()

    assert %{status: :ok} = OperationalHealth.snapshot().checks.embedplay

    {:ok, _provider} = Streamix.Providers.mark_embedplay_degraded(:resolver_outdated)
    snapshot = OperationalHealth.snapshot()

    assert snapshot.status == :degraded

    assert %{status: :degraded, reason: "resolver_outdated", degraded_at: %DateTime{}} =
             snapshot.checks.embedplay
  end

  test "reports an exhausted Animezey quota as a degraded paused subsystem" do
    configure_animezey()
    quota_key = "animezey:quota:#{Date.utc_today()}"
    {:ok, "OK"} = Redix.command(:streamix_redis, ["SET", quota_key, "8000", "EX", "60"])

    on_exit(fn -> Redix.command(:streamix_redis, ["DEL", quota_key]) end)

    snapshot = OperationalHealth.snapshot()

    assert snapshot.status == :degraded

    assert %{
             status: :degraded,
             state: :playback_unavailable,
             count: 8_000,
             limit: 8_000,
             remaining: 0,
             resumes_in_seconds: resumes_in_seconds
           } = snapshot.checks.animezey

    assert resumes_in_seconds in 1..86_405
  end

  test "distinguishes a paused background sync from available playback" do
    configure_animezey()
    quota_key = "animezey:quota:#{Date.utc_today()}"
    original = Application.get_env(:streamix, QuotaGuard)

    Application.put_env(:streamix, QuotaGuard, daily_limit: 10, playback_reserve: 2)
    {:ok, "OK"} = Redix.command(:streamix_redis, ["SET", quota_key, "8", "EX", "60"])

    on_exit(fn ->
      Redix.command(:streamix_redis, ["DEL", quota_key])

      if original do
        Application.put_env(:streamix, QuotaGuard, original)
      else
        Application.delete_env(:streamix, QuotaGuard)
      end
    end)

    snapshot = OperationalHealth.snapshot()

    assert snapshot.status == :degraded

    assert %{
             status: :degraded,
             state: :background_paused,
             background_remaining: 0,
             playback_reserve: 2,
             remaining: 2
           } = snapshot.checks.animezey
  end

  test "reports an operator session renewal requirement without exposing credentials" do
    configure_animezey(session_cookie: nil)
    snapshot = OperationalHealth.snapshot()

    assert %{status: :degraded, state: :session_required, session: session} =
             snapshot.checks.animezey

    refute session.configured
    refute Map.has_key?(snapshot.checks.animezey, :session_cookie)
  end

  defp configure_animezey(attrs \\ []) do
    previous = Application.get_env(:streamix, :animezey_provider)

    config =
      [
        enabled: true,
        url: "https://animezey.download",
        session_cookie: "animezey_session=test-cookie",
        session_expires_at: System.system_time(:second) + 3_600
      ]
      |> Keyword.merge(attrs)

    Application.put_env(:streamix, :animezey_provider, config)
    Session.headers()

    on_exit(fn ->
      if previous do
        Application.put_env(:streamix, :animezey_provider, previous)
      else
        Application.delete_env(:streamix, :animezey_provider)
      end

      Session.headers()
    end)
  end
end
