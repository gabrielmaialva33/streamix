defmodule Streamix.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Streamix.SafeLog
  alias Streamix.Torrent
  alias Streamix.Torrent.{Reaper, StreamRegistry, StreamSessionSupervisor}

  @impl true
  def start(_type, _args) do
    # Configure DNS resolution to avoid stale cache issues in containers
    # The BEAM's default inet resolver can cache DNS indefinitely
    configure_dns_resolver()

    # Pass web URL configuration into the outbound domain policy at the composition root.
    endpoint = Application.fetch_env!(:streamix, StreamixWeb.Endpoint)
    Application.put_env(:streamix, :iptv_public_host, get_in(endpoint, [:url, :host]))

    opts = [strategy: :one_for_one, name: Streamix.Supervisor]
    Supervisor.start_link(children(), opts)
  end

  @doc false
  def children do
    [
      [
        StreamixWeb.Telemetry,
        Streamix.Repo
      ],
      maybe_oban_startup_recovery_child(),
      [
        {Streamix.RateLimit, clean_period: :timer.minutes(10)},
        {Task.Supervisor, name: Streamix.TaskSupervisor},
        StreamixWeb.Helpers.ImageCache,
        Streamix.AI.SearchHealth,
        Streamix.Embedplay.Sessions,
        Streamix.Embedplay.Health,
        {Redix, {redis_url(), [name: :streamix_redis]}},
        # L1 in-memory cache (ConCache) for hot data
        {ConCache,
         [
           name: :streamix_l1_cache,
           ttl_check_interval: Streamix.Cache.l1_ttl_check_interval(),
           global_ttl: Streamix.Cache.l1_ttl(),
           # No `touch_on_read`. ConCache renews an item's own TTL on every
           # read and offers no absolute max-age, so any key read more often
           # than its TTL never expires: `Cache.fetch/3` keeps answering from
           # L1 and never revisits L2, which means a short-TTL entry can
           # outlive its Redis copy until the node restarts. The day-stable
           # `home` shelves are the visible case — a viewer would keep seeing
           # yesterday's rows. Expiry is the point of a TTL; renewing it on
           # read deletes the guarantee for exactly the entries that matter.
           # Default 5 s was too tight when multiple HomeLive sections all
           # hit `Profile.get_user_profile/1` at the same time and the
           # loser of the race waited on the lock, hit 5 s, crashed and
           # fell back to []. The real fix landed elsewhere (prefetch in
           # HomeLive.Data warms the entry and Qdrant batch fetch
           # collapsed the profile compute itself); 3 s is enough head-
           # room over the warmed steady state without hiding genuine
           # tail-latency outliers behind 15 s of held requests.
           acquire_lock_timeout: :timer.seconds(3)
         ]},
        # HTTP connection pool for sync operations (high concurrency)
        # conn_opts includes DNS cache timeout to avoid stale connections
        {Finch,
         name: Streamix.Finch,
         pools: %{
           # Default pool for API calls during sync
           # conn_max_idle_time forces connection refresh for DNS changes
           :default => [
             size: 50,
             count: 4,
             conn_max_idle_time: :timer.minutes(1)
           ]
         }},
        # Dedicated pool for long-lived VOD/Live proxy sockets. Keeping
        # it separate prevents player traffic from exhausting checkout
        # capacity needed by sync, image, metadata and health requests.
        {Finch, name: Streamix.StreamFinch, pools: stream_finch_pools()},
        # Keep-alive HTTP/1 pool for the HLS gateway's playlist, key and
        # segment fetches, so consecutive segments from one CDN host reuse a
        # warm TCP/TLS connection instead of handshaking per segment.
        {Finch, name: Streamix.HlsFinch, pools: hls_finch_pools()},
        # Dedicated pool for Animezey. Isolates its sequential, rate-limited
        # traffic from the shared sync pool, and — when ANIMEZEY_PROXY is
        # set — routes every request through a residential/ISP proxy so a
        # datacenter VPS egresses from an allowed ASN (the upstream 403s
        # datacenter IPs). Finch tunnels the HTTPS upstream via CONNECT.
        {Finch, name: Streamix.AnimezeyFinch, pools: animezey_finch_pools()},
        # Animezey media. A download ticket is bound to the IP that requested
        # it, so the bytes leave through the same proxy as the API, on their
        # own pool: viewers hold connections for minutes and must not starve
        # the ticket requests or the sync.
        {Finch, name: Streamix.AnimezeyMediaFinch, pools: animezey_media_finch_pools()},
        # Re-pins public DNS resolvers (1.1.1.1, 8.8.8.8) on top of
        # /etc/resolv.conf — see DnsKeeper module doc for why this is
        # needed on the Docker bridge network.
        Streamix.Security.HttpPools,
        Streamix.Iptv.Content.CardSnapshotCache,
        Streamix.DnsKeeper,
        {DNSCluster, query: Application.get_env(:streamix, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Streamix.PubSub},
        Streamix.RuntimeBootstrap,
        # NOTE: Content caching uses Redis via Streamix.Cache (cluster-ready)
        # Redirect-chain resolution cache (single-flight) — keeps the
        # first /api/stream/proxy hit fast by piggy-backing on a prewarm
        # task fired from PlayerLive.mount/3.
        Streamix.Iptv.Streaming.RedirectResolver,
        # HLS gateway sessions and per-provider fetch leases for Xtream
        # VOD delivered as `m3u8`.
        Streamix.Iptv.Streaming.XtreamHls.Sessions,
        # Per-item delivery decisions (HLS gateway or direct client) for
        # `direct_client_playback` providers, cached with single-flight.
        Streamix.Iptv.Streaming.DeliveryProbe,
        # Short shared single-flight cache of HLS segments: prefetched
        # segments wait here for the player, and concurrent viewers share one
        # upstream fetch per segment.
        Streamix.Hls.SegmentCache,
        # Operator-injected Animezey session and expiring download tickets.
        Streamix.Animezey.Session,
        Streamix.Animezey.UrlCache,
        # Provider capabilities, per-media health and upstream connection leases.
        Streamix.Iptv.Streaming.ProviderRuntime,
        # Xtream circuit breaker (Netflix-style resilience)
        Streamix.Iptv.XtreamCircuitBreaker
      ],
      maybe_provider_health_monitor_child(),
      [
        # 24h stations: one process per on-air station.
        Streamix.Programming.Supervisor,
        # Stream multiplexer infrastructure (1 upstream → N downstream)
        {Registry, keys: :unique, name: Streamix.StreamRegistry},
        {Streamix.Iptv.StreamMultiplexerSupervisor, []},
        # VOD block multiplexer: viewers seek independently, so sharing
        # happens per block instead of per connection.
        Streamix.Iptv.Streaming.VodMultiplexer.BlockStore,
        {Streamix.Iptv.Streaming.VodMultiplexer.Supervisor, []},
        # Watch Party room processes use distributed `:global` names so one
        # authoritative timeline is shared across clustered Phoenix nodes.
        {DynamicSupervisor, name: Streamix.WatchParty.RoomSupervisor, strategy: :one_for_one}
        # Torrent infrastructure (gated by config — only starts when the
        # torrent provider is enabled). Per-info_hash StreamSession
        # processes register in the Registry, are spawned via the
        # DynamicSupervisor, and the Reaper sweeps stragglers off rqbit
        # every 5 min.
      ],
      maybe_torrent_children(),
      [
        StreamixWeb.Presence,
        # Workers depend on Finch, Redis, PubSub and the domain processes
        # above. Starting Oban after them also makes it stop before them,
        # preventing in-flight jobs from failing while dependencies are
        # already gone during a deploy.
        {Oban, Application.fetch_env!(:streamix, Oban)}
      ],
      maybe_provider_bootstrap_child(),
      Streamix.Queue.Supervisor.child_spec_if_enabled(),
      # Start serving requests only after every runtime dependency is ready.
      [StreamixWeb.Endpoint]
    ]
    |> Enum.concat()
  end

  defp maybe_oban_startup_recovery_child do
    if Application.get_env(:streamix, :recover_orphaned_jobs_on_startup, false) do
      [Streamix.ObanStartupRecovery]
    else
      []
    end
  end

  defp maybe_provider_health_monitor_child do
    if Application.get_env(:streamix, :provider_health_monitor_enabled, true) do
      [
        # Background provider-health sampler keeps ETS warm so LV mounts
        # don't block on the 4s upstream probe.
        Streamix.Iptv.ProviderHealthMonitor
      ]
    else
      []
    end
  end

  defp maybe_provider_bootstrap_child do
    if Application.get_env(:streamix, :env) == :test do
      []
    else
      [{Streamix.ProviderBootstrap, []}]
    end
  end

  defp maybe_torrent_children do
    if Torrent.enabled?() do
      [
        {Registry, keys: :unique, name: StreamRegistry},
        {DynamicSupervisor, name: StreamSessionSupervisor, strategy: :one_for_one},
        Reaper
      ]
    else
      []
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    StreamixWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp redis_url do
    Application.get_env(:streamix, :redis_url, "redis://localhost:6379")
  end

  defp stream_finch_pools do
    Application.get_env(:streamix, :stream_finch_pools, %{
      :default => [
        size: 25,
        count: 4,
        # Finch currently documents HTTP/2 response streaming as having no
        # backpressure mechanism, which is a poor fit for large media bodies.
        protocols: [:http1],
        conn_max_idle_time: :timer.seconds(10),
        pool_max_idle_time: :timer.minutes(5)
      ]
    })
  end

  # One pool per {scheme, host, port}: sized above the per-provider fetch
  # lease cap (16) plus prefetches, idle connections kept long enough to
  # carry a playback from one segment to the next.
  defp hls_finch_pools do
    Application.get_env(:streamix, :hls_finch_pools, %{
      :default => [
        size: 32,
        count: 1,
        protocols: [:http1],
        conn_opts: [transport_opts: [timeout: 5_000]],
        conn_max_idle_time: :timer.seconds(30),
        pool_max_idle_time: :timer.minutes(5)
      ]
    })
  end

  # Single low-concurrency pool for Animezey's sequential, rate-limited API.
  defp animezey_finch_pools do
    %{
      :default =>
        [
          size: 10,
          count: 1,
          protocols: [:http1],
          conn_max_idle_time: :timer.seconds(30),
          pool_max_idle_time: :timer.minutes(5)
        ] ++ animezey_proxy_conn_opts()
    }
  end

  # HTTP/1 for the same reason as the stream pool: Finch has no backpressure
  # for HTTP/2 response bodies.
  defp animezey_media_finch_pools do
    %{
      :default =>
        [
          size: 25,
          count: 2,
          protocols: [:http1],
          conn_max_idle_time: :timer.seconds(10),
          pool_max_idle_time: :timer.minutes(5)
        ] ++ animezey_proxy_conn_opts()
    }
  end

  # When `:animezey_proxy` is configured (ANIMEZEY_PROXY), every connection
  # tunnels the HTTPS upstream through that HTTP(S) proxy via CONNECT, so a
  # datacenter VPS egresses from a residential/ISP IP that the upstream
  # accepts. No proxy configured → a plain isolated pool.
  defp animezey_proxy_conn_opts do
    case Application.get_env(:streamix, :animezey_proxy) do
      proxy when is_list(proxy) ->
        [
          conn_opts: [
            proxy: {proxy[:scheme], proxy[:host], proxy[:port], []},
            proxy_headers: proxy[:headers]
          ]
        ]

      _nil ->
        []
    end
  end

  # Configure Erlang's DNS resolver to avoid stale cache in containers
  # This is critical for Cloudflare Workers endpoints that use anycast IPs
  defp configure_dns_resolver do
    # Use the Erlang DNS client (inet_res) directly against public
    # resolvers and bypass Docker's embedded 127.0.0.11, which we have
    # seen flap with transient :nxdomain bursts under load. `:file`
    # only matches /etc/hosts entries; `:native` is dropped on purpose
    # so a momentary glibc hiccup never contaminates the result.
    :inet_db.set_lookup([:dns, :file])

    # Public nameservers (1.1.1.1, 1.0.0.1, 8.8.8.8) are added by
    # `Streamix.DnsKeeper` and re-applied on a short interval so the
    # `inet_db` resolv.conf re-read does not strip them.

    # Force IPv4-only resolution. The Docker default bridge network has
    # no IPv6 connectivity, but the BEAM resolver otherwise prefers AAAA
    # for dual-stack hosts (Cloudflare Workers, Stripe, TMDB) and Mint
    # surfaces the failed connect as :nxdomain, killing Animezey sync.
    :inet_db.set_inet6(false)

    # Disable BEAM DNS cache entirely. We hit a class of failures where a
    # transient :nxdomain (e.g. the Docker embedded resolver hiccupping
    # for one heartbeat) gets cached with the negative SOA TTL of the
    # zone — for the upstream CDN that ttl can be tens of minutes — and
    # locks every Finch checkout into :nxdomain even though the upstream
    # is healthy again. Cache size 0 forces a fresh lookup per connect,
    # which is fine: Animezey pacing already throttles the request rate
    # and Cloudflare's anycast resolver is sub-ms.
    :inet_db.set_cache_size(0)
    :inet_db.set_cache_refresh(60_000)

    # Clear any existing DNS cache on startup
    :inet_db.clear_cache()

    :ok
  rescue
    # If inet_db operations fail, log warning but don't crash
    error ->
      require Logger
      Logger.warning("[DNS] Failed to configure resolver", reason: SafeLog.redact_inspect(error))
      :ok
  end
end
