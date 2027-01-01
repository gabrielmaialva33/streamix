defmodule Streamix.Iptv.ProviderHealthMonitorTest do
  use ExUnit.Case, async: true

  alias Streamix.Iptv.ProviderHealthMonitor

  test "the banner speaks only of the IPTV providers" do
    animezey_down = %{provider_type: :animezey, status: :unhealthy}

    assert ProviderHealthMonitor.banner([]) == nil
    assert ProviderHealthMonitor.banner([animezey_down]) == nil
    assert ProviderHealthMonitor.banner([animezey_down, xtream(:healthy)]) == nil
    assert ProviderHealthMonitor.banner([xtream(:unknown)]) == nil
    assert ProviderHealthMonitor.banner([xtream(:healthy), xtream(:degraded)]) == :degraded
    assert ProviderHealthMonitor.banner([xtream(:unhealthy), xtream(:degraded)]) == :unhealthy
  end

  defp xtream(status), do: %{provider_type: :xtream, status: status}
end
