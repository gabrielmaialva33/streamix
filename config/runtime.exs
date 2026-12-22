import Config
import Dotenvy

alias Streamix.RuntimeConfig

# Development may use the repository .env file. Test and production are
# process-only so a development/production URL can never leak into test runs.
env =
  RuntimeConfig.load_environment(config_env(), System.get_env(), fn sources ->
    source!(sources)
  end)

# Helper to get env value
get_env = fn key ->
  case env do
    %{^key => value} when is_binary(value) and value != "" -> value
    _ -> System.get_env(key)
  end
end

infer_test_database_url = fn
  nil ->
    nil

  database_url ->
    uri = URI.parse(database_url)

    case uri.path do
      "/" <> database_name when database_name != "" ->
        test_database_name =
          cond do
            String.ends_with?(database_name, "_test") ->
              database_name

            String.ends_with?(database_name, "_dev") ->
              String.replace_suffix(database_name, "_dev", "_test")

            true ->
              database_name <> "_test"
          end

        %{uri | path: "/" <> test_database_name}
        |> URI.to_string()

      _ ->
        database_url
    end
end

# Opt-in Xtream domain whitelist header; absent override uses Endpoint.url/0 (PHX_HOST).
config :streamix, :iptv_x_domain, get_env.("IPTV_X_DOMAIN")

# No forwarding header is trusted unless the actual socket peer is allowlisted.
config :streamix,
       :trusted_proxy_cidrs,
       get_env.("TRUSTED_PROXY_CIDRS")
       |> RuntimeConfig.csv()
       |> Streamix.Security.ClientIp.parse_cidrs!()

# Database URL. Development may read .env; test and production use process env.
# Example: ecto://user:pass@host/database
database_url =
  case config_env() do
    :test ->
      database_url =
        get_env.("TEST_DATABASE_URL") || infer_test_database_url.(get_env.("DATABASE_URL")) ||
          RuntimeConfig.local_test_database_url()

      allowed_hosts =
        get_env.("TEST_DATABASE_ALLOWED_HOSTS")
        |> RuntimeConfig.csv()
        |> Enum.map(&String.downcase/1)

      Streamix.RuntimeDatabaseSafety.validate_test_url!(database_url,
        allow_remote?:
          get_env.("ALLOW_REMOTE_TEST_DATABASE") ==
            Streamix.RuntimeDatabaseSafety.remote_override(),
        allowed_hosts: allowed_hosts
      )

    _ ->
      get_env.("DATABASE_URL")
  end ||
    raise """
    environment variable #{if config_env() == :test, do: "TEST_DATABASE_URL/DATABASE_URL", else: "DATABASE_URL"} is missing.
    For example: ecto://USER:PASS@HOST/DATABASE
    """

maybe_ipv6 =
  if RuntimeConfig.boolean!("ECTO_IPV6", get_env.("ECTO_IPV6"), false),
    do: [:inet6],
    else: []

repo_pool_size =
  case config_env() do
    :test ->
      RuntimeConfig.integer!(
        "TEST_POOL_SIZE",
        get_env.("TEST_POOL_SIZE"),
        System.schedulers_online() * 2,
        min: 1
      )

    _ ->
      RuntimeConfig.integer!("POOL_SIZE", get_env.("POOL_SIZE"), 10, min: 1)
  end

config :streamix, Streamix.Repo,
  url: database_url,
  pool_size: repo_pool_size,
  migration_lock: :pg_advisory_lock,
  socket_options: maybe_ipv6

# Redis URL. Tests default to local Redis and are isolated on database 15.
redis_url =
  case config_env() do
    :test ->
      explicit_test_url = get_env.("TEST_REDIS_URL")

      source_url =
        explicit_test_url || get_env.("REDIS_URL") || RuntimeConfig.local_test_redis_url()

      allowed_hosts =
        get_env.("TEST_REDIS_ALLOWED_HOSTS")
        |> RuntimeConfig.csv()
        |> Enum.map(&String.downcase/1)

      Streamix.RuntimeRedisSafety.prepare_test_url!(source_url,
        explicit?: is_binary(explicit_test_url),
        allow_remote?:
          get_env.("ALLOW_REMOTE_TEST_REDIS") ==
            Streamix.RuntimeRedisSafety.remote_override(),
        allowed_hosts: allowed_hosts
      )

    _ ->
      get_env.("REDIS_URL") || "redis://localhost:6379"
  end

config :streamix, :redis_url, redis_url

# Provider password encryption key (AES-256-GCM)
# Generate with: mix phx.gen.secret 32
provider_encryption_key = get_env.("PROVIDER_ENCRYPTION_KEY")

if config_env() == :prod and
     (is_nil(provider_encryption_key) or String.trim(provider_encryption_key) == "") do
  raise """
  environment variable PROVIDER_ENCRYPTION_KEY is missing or empty.
  Without it, provider passwords will be stored in plaintext.
  You can generate one by calling: mix phx.gen.secret 32
  """
end

config :streamix, :provider_encryption_key, provider_encryption_key

# Stripe billing configuration.
#
# Self-service checkout is enabled when STRIPE_SECRET_KEY is present. Webhooks
# require STRIPE_WEBHOOK_SECRET and should point to /api/billing/webhooks/stripe.
config :streamix, :stripe,
  secret_key: get_env.("STRIPE_SECRET_KEY"),
  webhook_secret: get_env.("STRIPE_WEBHOOK_SECRET")

# Global provider configuration (optional)
# Set GLOBAL_PROVIDER_ENABLED=true to enable
if RuntimeConfig.boolean!(
     "GLOBAL_PROVIDER_ENABLED",
     get_env.("GLOBAL_PROVIDER_ENABLED"),
     false
   ) do
  config :streamix, :global_provider,
    enabled: true,
    name: get_env.("GLOBAL_PROVIDER_NAME") || "Streamix Global",
    url: get_env.("GLOBAL_PROVIDER_URL"),
    username: get_env.("GLOBAL_PROVIDER_USERNAME"),
    password: get_env.("GLOBAL_PROVIDER_PASSWORD")
else
  config :streamix, :global_provider, enabled: false
end

# TMDB API configuration (optional, for enriched movie metadata).
#
# The default profile (`:streamix, :tmdb`) is used for Xtream ingestion.
# The `:animezey` profile can override the api_token to isolate its quota.
# `ANIMEZEY_TMDB_API_TOKEN` feeds that profile.
if tmdb_token = get_env.("TMDB_API_TOKEN") do
  config :streamix, :tmdb,
    enabled: true,
    api_token: tmdb_token
else
  config :streamix, :tmdb, enabled: false
end

# Pool of TMDB tokens for the `:animezey` profile. Round-robin rotation
# (see `Streamix.Iptv.TmdbTokenPool`) triples effective throughput and
# gives retries a different bucket to fall back to when one token hits
# TMDB's per-token rate ceiling. `api_token` is kept as the first element
# so callers that read the flat field (e.g. `enabled?/1`) still work.
animezey_tmdb_tokens =
  ["ANIMEZEY_TMDB_API_TOKEN", "ANIMEZEY_TMDB_API_TOKEN_2", "ANIMEZEY_TMDB_API_TOKEN_3"]
  |> Enum.map(get_env)
  |> Enum.filter(&(is_binary(&1) and &1 != ""))

if animezey_tmdb_tokens != [] do
  config :streamix, :tmdb_animezey,
    enabled: true,
    api_token: List.first(animezey_tmdb_tokens),
    api_tokens: animezey_tmdb_tokens
end

# Image resize proxy — cache dir is a volume on the VPS so restarts
# don't throw away the already-encoded thumbnails.
config :streamix, StreamixWeb.Api.V1.ImageResizeController,
  cache_dir: get_env.("IMAGE_CACHE_DIR") || "/app/data/image_cache"

# Animezey daily safety budget. Background ingestion stops before the hard
# limit so interactive ticket resolution retains guaranteed capacity.
animezey_daily_limit =
  RuntimeConfig.integer!("ANIMEZEY_DAILY_LIMIT", get_env.("ANIMEZEY_DAILY_LIMIT"), 8_000, min: 1)

animezey_playback_reserve =
  RuntimeConfig.integer!(
    "ANIMEZEY_PLAYBACK_RESERVE",
    get_env.("ANIMEZEY_PLAYBACK_RESERVE"),
    1_000,
    min: 0
  )

if animezey_playback_reserve >= animezey_daily_limit do
  raise ArgumentError, "ANIMEZEY_PLAYBACK_RESERVE must be lower than ANIMEZEY_DAILY_LIMIT"
end

config :streamix, Streamix.Animezey.QuotaGuard,
  daily_limit: animezey_daily_limit,
  playback_reserve: animezey_playback_reserve

config :streamix, Streamix.Animezey.Pacer,
  requests_per_second:
    RuntimeConfig.integer!(
      "ANIMEZEY_REQUESTS_PER_SECOND",
      get_env.("ANIMEZEY_REQUESTS_PER_SECOND"),
      1,
      min: 1
    ),
  tmdb_requests_per_second:
    RuntimeConfig.integer!("ANIMEZEY_TMDB_RPS", get_env.("ANIMEZEY_TMDB_RPS"), 10, min: 1)

# TomatoAnimes API — bearer token provides access to search + metadata
# endpoints (https://edge.betomato.com/v2). Disabled when the env var
# is absent; enabled automatically when set.
if tomato_token = get_env.("TOMATO_BEARER_TOKEN") do
  config :streamix, :tomato,
    enabled: true,
    bearer_token: tomato_token,
    base_url: get_env.("TOMATO_BASE_URL") || "https://edge.betomato.com"
else
  config :streamix, :tomato, enabled: false
end

# Animezey uses an operator-injected session. Automated Turnstile solving is
# deliberately not configured here: headless browsers are rejected upstream.
if RuntimeConfig.boolean!("ANIMEZEY_ENABLED", get_env.("ANIMEZEY_ENABLED"), false) do
  animezey_url = get_env.("ANIMEZEY_URL") || "https://animezey.download"
  animezey_uri = URI.parse(animezey_url)

  unless animezey_uri.scheme in ["http", "https"] and is_binary(animezey_uri.host) and
           animezey_uri.host != "" and is_nil(animezey_uri.userinfo) do
    raise ArgumentError, "invalid ANIMEZEY_URL; expected an http(s) URL without userinfo"
  end

  animezey_session_expires_at =
    case get_env.("ANIMEZEY_SESSION_EXPIRES_AT") do
      nil ->
        nil

      value ->
        RuntimeConfig.integer!("ANIMEZEY_SESSION_EXPIRES_AT", value, 0, min: 1)
    end

  config :streamix, :animezey_provider,
    enabled: true,
    url: String.trim_trailing(animezey_url, "/"),
    session_cookie: get_env.("ANIMEZEY_SESSION_COOKIE"),
    session_token: get_env.("ANIMEZEY_SESSION_TOKEN"),
    session_expires_at: animezey_session_expires_at

  # Optional egress proxy for Animezey. The upstream rejects datacenter
  # ASNs at the application layer (403 SESSION_REQUIRED) even with a valid
  # session, so a production VPS must egress through a residential/ISP
  # proxy. Finch tunnels the HTTPS upstream through an HTTP(S) proxy with
  # CONNECT; SOCKS5 is not supported. Prefer IP-whitelist auth at the
  # proxy (no userinfo in the URL) to keep the credential out of the
  # environment; userinfo, when present, becomes Proxy-Authorization.
  animezey_proxy =
    case get_env.("ANIMEZEY_PROXY") do
      blank when blank in [nil, ""] ->
        nil

      raw ->
        uri = URI.parse(raw)

        scheme =
          case uri.scheme do
            "http" ->
              :http

            "https" ->
              :https

            _ ->
              raise ArgumentError,
                    "invalid ANIMEZEY_PROXY; expected http(s)://[user:pass@]host:port"
          end

        unless is_binary(uri.host) and uri.host != "" and is_integer(uri.port) do
          raise ArgumentError, "invalid ANIMEZEY_PROXY; host and port are required"
        end

        headers =
          case uri.userinfo do
            nil -> []
            info -> [{"proxy-authorization", "Basic " <> Base.encode64(info)}]
          end

        [scheme: scheme, host: uri.host, port: uri.port, headers: headers]
    end

  config :streamix, :animezey_proxy, animezey_proxy
else
  config :streamix, :animezey_provider, enabled: false
  config :streamix, :animezey_proxy, nil
end

# Torrent aggregator provider. Off by default — it requires an rqbit
# sidecar to be reachable and brings its own resource/legal footprint,
# so opt-in. RQBIT_URL points at the sidecar's HTTP API. Always off in
# test: the suite boots its own Registry/stub processes and would
# collide with the application-supervised ones.
if config_env() != :test and
     RuntimeConfig.boolean!("TORRENT_ENABLED", get_env.("TORRENT_ENABLED"), false) do
  config :streamix, :torrent_provider,
    enabled: true,
    rqbit_url: get_env.("RQBIT_URL") || "http://rqbit:3030",
    # Shared secret sent as `X-Internal-Auth` on every rqbit call. rqbit
    # has no auth of its own, so when it is reachable over a public
    # hostname an edge/WAF rule must reject requests missing this header.
    rqbit_auth_secret: get_env.("RQBIT_AUTH_SECRET")

  config :streamix, :torrent_source_endpoints,
    eztv: get_env.("EZTV_SOURCE_URL"),
    gratistorrent: get_env.("GRATISTORRENT_SOURCE_URL"),
    comandotorrent: get_env.("COMANDOTORRENT_SOURCE_URL")

  # Native HTML scrapers for BR torrent sites (dubbed/dual movies). Each
  # source ships verified mirrors and selectors
  # (Streamix.Torrent.Sources.ComandoTorrent / GratisTorrent) and is on
  # whenever the torrent provider is. These variables only override the
  # defaults; unset ones keep them. See docs/torrent-br-sources.md.
  #
  #   *_ENABLED=false     switch the scraper off (the JSON feed is used instead)
  #   *_BASE_URLS         ordered, comma-separated mirror list (replaces defaults)
  #   *_BASE_URL          legacy single URL, tried before the default mirrors
  #   *_MAX_PAGES         newest listing pages crawled per nightly run
  torrent_scraper = fn prefix ->
    max_pages =
      case get_env.(prefix <> "_MAX_PAGES") do
        nil -> nil
        value -> RuntimeConfig.integer!(prefix <> "_MAX_PAGES", value, 5, min: 1, max: 5_000)
      end

    [
      enabled: RuntimeConfig.boolean!(prefix <> "_ENABLED", get_env.(prefix <> "_ENABLED"), true),
      base_urls:
        case RuntimeConfig.csv(get_env.(prefix <> "_BASE_URLS")) do
          [] -> nil
          urls -> urls
        end,
      base_url: get_env.(prefix <> "_BASE_URL"),
      list_path: get_env.(prefix <> "_LIST_PATH"),
      page_path: get_env.(prefix <> "_PAGE_PATH"),
      search_path: get_env.(prefix <> "_SEARCH_PATH"),
      post_link_selector: get_env.(prefix <> "_POST_SELECTOR"),
      max_pages: max_pages
    ]
  end

  config :streamix, :torrent_scrapers,
    comandotorrent: torrent_scraper.("COMANDOTORRENT"),
    gratistorrent: torrent_scraper.("GRATISTORRENT")
else
  config :streamix, :torrent_provider, enabled: false
end

# Public iframe embeds are ordered fallback sources. They never inherit
# activation in tests, and their URLs contain no provider credentials.
config :streamix, :embed_providers,
  enabled:
    config_env() != :test and
      RuntimeConfig.boolean!("EMBED_ENABLED", get_env.("EMBED_ENABLED"), true),
  providers: [
    %{
      slug: "bingeapi",
      name: "BingeAPI",
      url: "https://bingeapi.st",
      origin: "https://bingeapi.st",
      movie_template: "https://bingeapi.st/embed/movie/{id}",
      episode_template: "https://bingeapi.st/embed/tv/{id}/{season}/{episode}"
    },
    %{
      slug: "viduki",
      name: "Viduki",
      url: "https://www.viduki.net",
      origin: "https://www.viduki.net",
      movie_template: "https://www.viduki.net/1/movie/{id}",
      episode_template: "https://www.viduki.net/1/tv/{id}/{season}/{episode}"
    }
  ]

# Embedplay is opt-in and never inherits activation in the test environment.
config :streamix, :embedplay,
  enabled:
    config_env() != :test and
      RuntimeConfig.boolean!("EMBEDPLAY_ENABLED", get_env.("EMBEDPLAY_ENABLED"), false),
  resolver_url: get_env.("EMBEDPLAY_RESOLVER_URL"),
  resolver_token: get_env.("EMBEDPLAY_RESOLVER_SECRET"),
  resolve_timeout_ms:
    RuntimeConfig.integer!(
      "EMBEDPLAY_RESOLVE_TIMEOUT_MS",
      get_env.("EMBEDPLAY_RESOLVE_TIMEOUT_MS"),
      45_000,
      min: 1_000,
      max: 120_000
    ),
  session_ttl_seconds:
    RuntimeConfig.integer!(
      "EMBEDPLAY_SESSION_TTL_SECONDS",
      get_env.("EMBEDPLAY_SESSION_TTL_SECONDS"),
      600,
      min: 30,
      max: 3_600
    ),
  idle_seconds:
    RuntimeConfig.integer!(
      "EMBEDPLAY_IDLE_SECONDS",
      get_env.("EMBEDPLAY_IDLE_SECONDS"),
      1_800,
      min: 30,
      max: 21_600
    ),
  max_sessions:
    RuntimeConfig.integer!("EMBEDPLAY_MAX_SESSIONS", get_env.("EMBEDPLAY_MAX_SESSIONS"), 128,
      min: 1,
      max: 1_024
    ),
  max_concurrent_fetches:
    RuntimeConfig.integer!(
      "EMBEDPLAY_MAX_CONCURRENT_FETCHES",
      get_env.("EMBEDPLAY_MAX_CONCURRENT_FETCHES"),
      64,
      min: 1,
      max: 512
    )

# Xtream VOD stored as `m3u8` plays through the HLS gateway. Every playlist,
# key and segment fetch holds a lease; at most this many run at once per
# provider, and a request beyond that waits up to the lease wait. See
# docs/xtream-hls-playback.md.
config :streamix, :xtream_hls,
  max_fetches_per_provider:
    RuntimeConfig.integer!(
      "XTREAM_HLS_MAX_FETCHES_PER_PROVIDER",
      get_env.("XTREAM_HLS_MAX_FETCHES_PER_PROVIDER"),
      16,
      min: 1,
      max: 256
    ),
  lease_wait_ms:
    RuntimeConfig.integer!(
      "XTREAM_HLS_LEASE_WAIT_MS",
      get_env.("XTREAM_HLS_LEASE_WAIT_MS"),
      5_000,
      min: 0,
      max: 30_000
    ),
  session_ttl_seconds:
    RuntimeConfig.integer!(
      "XTREAM_HLS_SESSION_TTL_SECONDS",
      get_env.("XTREAM_HLS_SESSION_TTL_SECONDS"),
      600,
      min: 30,
      max: 3_600
    ),
  idle_seconds:
    RuntimeConfig.integer!(
      "XTREAM_HLS_IDLE_SECONDS",
      get_env.("XTREAM_HLS_IDLE_SECONDS"),
      1_800,
      min: 60,
      max: 21_600
    ),
  max_sessions:
    RuntimeConfig.integer!(
      "XTREAM_HLS_MAX_SESSIONS",
      get_env.("XTREAM_HLS_MAX_SESSIONS"),
      2_048,
      min: 16,
      max: 100_000
    ),
  # Total deadline of one segment or key fetch. The measured CDN serves each
  # connection at ~0.5–1 Mbit/s, so a segment can take tens of seconds.
  media_timeout_ms:
    RuntimeConfig.integer!(
      "XTREAM_HLS_MEDIA_TIMEOUT_MS",
      get_env.("XTREAM_HLS_MEDIA_TIMEOUT_MS"),
      90_000,
      min: 5_000,
      max: 300_000
    ),
  # Lookahead: segments prefetched after the one a player asks for, and how
  # many prefetches a session may have in flight. 0 segments disables it.
  prefetch_segments:
    RuntimeConfig.integer!(
      "XTREAM_HLS_PREFETCH_SEGMENTS",
      get_env.("XTREAM_HLS_PREFETCH_SEGMENTS"),
      3,
      min: 0,
      max: 6
    ),
  prefetch_concurrency:
    RuntimeConfig.integer!(
      "XTREAM_HLS_PREFETCH_CONCURRENCY",
      get_env.("XTREAM_HLS_PREFETCH_CONCURRENCY"),
      3,
      min: 1,
      max: 6
    ),
  # Immutable VOD playlists kept per session, as templates.
  playlist_cache_bytes:
    RuntimeConfig.integer!(
      "XTREAM_HLS_PLAYLIST_CACHE_BYTES",
      get_env.("XTREAM_HLS_PLAYLIST_CACHE_BYTES"),
      8 * 1_024 * 1_024,
      min: 0,
      max: 64 * 1_024 * 1_024
    ),
  # Live channels: playlist refresh deadline, registry sliding window, idle
  # eviction and lookahead (at most the next segment).
  live_playlist_timeout_ms:
    RuntimeConfig.integer!(
      "XTREAM_HLS_LIVE_PLAYLIST_TIMEOUT_MS",
      get_env.("XTREAM_HLS_LIVE_PLAYLIST_TIMEOUT_MS"),
      8_000,
      min: 1_000,
      max: 30_000
    ),
  live_window_seconds:
    RuntimeConfig.integer!(
      "XTREAM_HLS_LIVE_WINDOW_SECONDS",
      get_env.("XTREAM_HLS_LIVE_WINDOW_SECONDS"),
      180,
      min: 30,
      max: 3_600
    ),
  live_idle_seconds:
    RuntimeConfig.integer!(
      "XTREAM_HLS_LIVE_IDLE_SECONDS",
      get_env.("XTREAM_HLS_LIVE_IDLE_SECONDS"),
      300,
      min: 30,
      max: 3_600
    ),
  live_prefetch_segments:
    RuntimeConfig.integer!(
      "XTREAM_HLS_LIVE_PREFETCH_SEGMENTS",
      get_env.("XTREAM_HLS_LIVE_PREFETCH_SEGMENTS"),
      1,
      min: 0,
      max: 1
    )

# Short shared single-flight cache of HLS segments (prefetched segments wait
# here for the player), bounded in memory.
config :streamix, :hls_segment_cache,
  ttl_ms:
    RuntimeConfig.integer!(
      "HLS_SEGMENT_CACHE_TTL_MS",
      get_env.("HLS_SEGMENT_CACHE_TTL_MS"),
      45_000,
      min: 0,
      max: 600_000
    ),
  max_bytes:
    RuntimeConfig.integer!(
      "HLS_SEGMENT_CACHE_MAX_BYTES",
      get_env.("HLS_SEGMENT_CACHE_MAX_BYTES"),
      128 * 1_024 * 1_024,
      min: 1_024 * 1_024,
      max: 4 * 1_024 * 1_024 * 1_024
    ),
  max_entry_bytes:
    RuntimeConfig.integer!(
      "HLS_SEGMENT_CACHE_MAX_ENTRY_BYTES",
      get_env.("HLS_SEGMENT_CACHE_MAX_ENTRY_BYTES"),
      16 * 1_024 * 1_024,
      min: 64 * 1_024,
      max: 64 * 1_024 * 1_024
    )

# Providers with `direct_client_playback` have each VOD item's delivery
# probed at play time and cached: HLS through the gateway, or a redirect of
# the client to the progressive CDN. See docs/xtream-direct-playback.md.
config :streamix, :xtream_delivery,
  hls_ttl_seconds:
    RuntimeConfig.integer!(
      "XTREAM_PROBE_HLS_TTL_SECONDS",
      get_env.("XTREAM_PROBE_HLS_TTL_SECONDS"),
      1_800,
      min: 60,
      max: 86_400
    ),
  direct_ttl_seconds:
    RuntimeConfig.integer!(
      "XTREAM_DIRECT_URL_TTL_SECONDS",
      get_env.("XTREAM_DIRECT_URL_TTL_SECONDS"),
      600,
      min: 30,
      max: 3_600
    ),
  # A live channel probed as TS (it keeps the live proxy).
  ts_ttl_seconds:
    RuntimeConfig.integer!(
      "XTREAM_PROBE_TS_TTL_SECONDS",
      get_env.("XTREAM_PROBE_TS_TTL_SECONDS"),
      1_800,
      min: 60,
      max: 86_400
    ),
  failure_ttl_seconds:
    RuntimeConfig.integer!(
      "XTREAM_PROBE_FAILURE_TTL_SECONDS",
      get_env.("XTREAM_PROBE_FAILURE_TTL_SECONDS"),
      120,
      min: 5,
      max: 3_600
    ),
  max_sources:
    RuntimeConfig.integer!(
      "XTREAM_PROBE_MAX_SOURCES",
      get_env.("XTREAM_PROBE_MAX_SOURCES"),
      6,
      min: 1,
      max: 32
    ),
  deadline_ms:
    RuntimeConfig.integer!(
      "XTREAM_PROBE_DEADLINE_MS",
      get_env.("XTREAM_PROBE_DEADLINE_MS"),
      20_000,
      min: 1_000,
      max: 60_000
    )

# External subtitles. Providers are tried in chain order; each is only
# used when its API key is present, so a missing key degrades to "no
# subtitle" instead of erroring. Both keys are free with signup.
config :streamix, :open_subtitles,
  api_key: get_env.("OPENSUBTITLES_API_KEY"),
  user_agent: get_env.("OPENSUBTITLES_USER_AGENT") || "Streamix v1"

config :streamix, :subdl, api_key: get_env.("SUBDL_API_KEY")

# AI Embeddings configuration for semantic search
# Set EMBEDDING_PROVIDER to choose: "gemini" (default) or "nvidia"
# Both can be configured for automatic fallback
config :streamix, :embeddings, provider: get_env.("EMBEDDING_PROVIDER") || "gemini"

# Production currently runs a single BEAM node. Any Oban job left in
# `executing` before that node starts is therefore an orphan from the previous
# container and can be made available immediately. Disable this before adding
# a second worker node.
config :streamix,
       :recover_orphaned_jobs_on_startup,
       config_env() == :prod and
         RuntimeConfig.boolean!(
           "OBAN_RECOVER_ORPHANED_ON_STARTUP",
           get_env.("OBAN_RECOVER_ORPHANED_ON_STARTUP"),
           true
         )

# Gemini AI configuration for embeddings (3072 dimensions)
if gemini_api_key = get_env.("GEMINI_API_KEY") do
  config :streamix, :gemini, api_key: gemini_api_key
end

# Title tag classification (Streamix.AI.TagClassifier). Uses GEMINI_API_KEY.
config :streamix, :tag_classifier,
  model: get_env.("TAG_CLASSIFIER_MODEL"),
  thinking_level: get_env.("TAG_CLASSIFIER_THINKING_LEVEL")

# NVIDIA NIM configuration for embeddings.
# 2026-06: NVIDIA moved the embedding API to the OpenAI-compatible
# `integrate.api.nvidia.com/v1` surface, which requires the namespaced model
# id (the old short form returns 404 "page not found").
# 2026-08-25: the whole nv-embedqa generation reached end of life and answers
# 410, so the default model moved to nvidia/nemotron-3-embed-1b at 2048
# dimensions. 2026-11-23: that one reached end of life as well; the default is
# now nvidia/nemotron-3.5-embed-1b, same 2048 dimensions. Changing the model
# usually changes the vector size, which means the
# Qdrant collections have to be recreated and reindexed — `Streamix.AI`
# reports `:dimension_mismatch` until they are.
# NVIDIA_EMBEDDING_DIMENSIONS is only needed for a model the app does not
# already know the size of.
nvidia_embedding_dimensions =
  case get_env.("NVIDIA_EMBEDDING_DIMENSIONS") do
    nil -> nil
    value -> RuntimeConfig.integer!("NVIDIA_EMBEDDING_DIMENSIONS", value, 0, min: 1)
  end

if nvidia_api_key = get_env.("NVIDIA_API_KEY") do
  config :streamix, :nvidia,
    api_key: nvidia_api_key,
    embedding_model: get_env.("NVIDIA_EMBEDDING_MODEL"),
    embedding_dimensions: nvidia_embedding_dimensions
end

# Sign-ups are closed unless opted in; the test suite exercises the open flow.
config :streamix, :registration,
  enabled:
    RuntimeConfig.boolean!(
      "REGISTRATION_ENABLED",
      get_env.("REGISTRATION_ENABLED"),
      config_env() == :test
    )

# Qdrant vector database configuration
# Required for semantic search functionality
config :streamix, :qdrant,
  enabled:
    config_env() != :test and
      RuntimeConfig.boolean!("QDRANT_ENABLED", get_env.("QDRANT_ENABLED"), true),
  url: get_env.("QDRANT_URL") || "http://localhost:6333",
  api_key: get_env.("QDRANT_API_KEY")

# RabbitMQ configuration for Broadway distributed workers.
# Tests must stay hermetic even when a developer's .env enables RabbitMQ.
if config_env() != :test and
     RuntimeConfig.boolean!("RABBITMQ_ENABLED", get_env.("RABBITMQ_ENABLED"), false) do
  config :streamix, :rabbitmq,
    enabled: true,
    connection: [
      host: get_env.("RABBITMQ_HOST") || "localhost",
      port:
        RuntimeConfig.integer!("RABBITMQ_PORT", get_env.("RABBITMQ_PORT"), 5_672,
          min: 1,
          max: 65_535
        ),
      username: get_env.("RABBITMQ_USERNAME") || "guest",
      password: get_env.("RABBITMQ_PASSWORD") || "guest",
      virtual_host: get_env.("RABBITMQ_VHOST") || "/"
    ],
    broadway: [
      # Keep at 1 to avoid Animezey rate limiting (tasks run sequentially)
      processor_concurrency:
        RuntimeConfig.integer!(
          "BROADWAY_CONCURRENCY",
          get_env.("BROADWAY_CONCURRENCY"),
          1,
          min: 1
        ),
      batcher_concurrency: 1,
      batch_size: 10,
      batch_timeout: 2_000
    ]
end

# Proxy URLs for CDN / reverse proxy domains
# These proxies handle mixed content, image caching, and stream delivery
# `:stream_proxy_urls` is the *pool* the StreamController.pick_source_proxy/2
# samples from on every redirect. Each entry is a fully-qualified base URL
# (no trailing slash) of a source nginx that knows how to proxy_pass to
# the IPTV upstream. Different sources should sit behind different ASNs so
# that a vauth IP banned for one source still works through the other.
#
# Comma-separated env: `STREAM_PROXY_URLS=https://source.mahina.fun,https://source2.mahina.fun`
# Falls back to the single `STREAM_PROXY_URL` for older deploys.
stream_proxy_urls =
  get_env.("STREAM_PROXY_URLS")
  |> RuntimeConfig.csv()

case get_env.("STREAM_PROXY_BACKEND") do
  "redirect" -> config :streamix, :stream_proxy_backend, :redirect
  "beam" -> config :streamix, :stream_proxy_backend, :beam
  _ -> :ok
end

# Xtream's reported `max_connections` is frequently wrong — accounts that
# advertise 1 often serve several streams happily. Left unset, the reported
# value is honoured; set it to override for live traffic.
live_connection_ceiling =
  case get_env.("LIVE_CONNECTION_CEILING") do
    value when value in [nil, ""] -> nil
    value -> RuntimeConfig.integer!("LIVE_CONNECTION_CEILING", value, 1, min: 1)
  end

account_connection_limit =
  case get_env.("ACCOUNT_CONNECTION_LIMIT") do
    value when value in [nil, ""] -> nil
    value -> RuntimeConfig.integer!("ACCOUNT_CONNECTION_LIMIT", value, 1, min: 1)
  end

config :streamix,
  account_connection_limit: account_connection_limit,
  iptv_upstream_user_agent: get_env.("IPTV_UPSTREAM_USER_AGENT") || "IPTVSmartersPlayer",
  live_connection_ceiling: live_connection_ceiling,
  live_multiplexer_enabled:
    RuntimeConfig.boolean!("LIVE_MULTIPLEXER_ENABLED", get_env.("LIVE_MULTIPLEXER_ENABLED"), true),
  live_mux_idle_timeout_ms:
    RuntimeConfig.integer!(
      "LIVE_MUX_IDLE_TIMEOUT_MS",
      get_env.("LIVE_MUX_IDLE_TIMEOUT_MS"),
      2_000,
      min: 0,
      max: 60_000
    ),
  live_mux_stream_idle_timeout_ms:
    RuntimeConfig.integer!(
      "LIVE_MUX_STREAM_IDLE_TIMEOUT_MS",
      get_env.("LIVE_MUX_STREAM_IDLE_TIMEOUT_MS"),
      45_000,
      min: 5_000,
      max: 300_000
    ),
  vod_multiplexer_enabled:
    RuntimeConfig.boolean!("VOD_MULTIPLEXER_ENABLED", get_env.("VOD_MULTIPLEXER_ENABLED"), false),
  vod_connection_ceiling:
    RuntimeConfig.integer!(
      "VOD_CONNECTION_CEILING",
      get_env.("VOD_CONNECTION_CEILING"),
      4,
      min: 1
    ),
  vod_block_size_bytes:
    RuntimeConfig.integer!(
      "VOD_BLOCK_SIZE_BYTES",
      get_env.("VOD_BLOCK_SIZE_BYTES"),
      4 * 1_024 * 1_024,
      min: 256 * 1_024,
      max: 64 * 1_024 * 1_024
    ),
  vod_open_range_window_bytes:
    RuntimeConfig.integer!(
      "VOD_OPEN_RANGE_WINDOW_BYTES",
      get_env.("VOD_OPEN_RANGE_WINDOW_BYTES"),
      16 * 1_024 * 1_024,
      min: 1_024 * 1_024
    ),
  vod_readahead_blocks:
    RuntimeConfig.integer!(
      "VOD_READAHEAD_BLOCKS",
      get_env.("VOD_READAHEAD_BLOCKS"),
      1,
      min: 0,
      max: 8
    ),
  vod_cache_dir: get_env.("VOD_CACHE_DIR"),
  vod_cache_max_bytes:
    RuntimeConfig.integer!(
      "VOD_CACHE_MAX_BYTES",
      get_env.("VOD_CACHE_MAX_BYTES"),
      20 * 1_024 * 1_024 * 1_024,
      min: 256 * 1_024 * 1_024
    ),
  stream_proxy_url: get_env.("STREAM_PROXY_URL") || "https://source.mahina.fun",
  stream_proxy_urls: stream_proxy_urls,
  tmdb_proxy_url: get_env.("TMDB_PROXY_URL") || "https://tmdb.mahina.fun",
  imgmxa_proxy_url: get_env.("IMGMXA_PROXY_URL") || "https://imgmxa.mahina.fun",
  image_proxy_url: get_env.("IMAGE_PROXY_URL") || "https://img.mahina.fun",
  # Public hostname of the Animezey direct-stream nginx proxy. Catalog
  # URLs for Animezey content point straight at it instead of
  # `/api/stream/proxy`, so 4K MKV bytes never traverse the BEAM and
  # we sidestep Cloudflare's 524 origin timeout. Falsy disables the
  # direct route and keeps the legacy proxy flow.
  animezey_direct_proxy_url: get_env.("ANIMEZEY_DIRECT_PROXY_URL"),
  # Shared secret presented by the gindex nginx to the resolve-only
  # endpoint via `X-Internal-Auth`. Required for the direct route to
  # function — when unset the controller responds with 401 and the
  # nginx Lua falls back through its error handler.
  animezey_resolve_secret: get_env.("ANIMEZEY_RESOLVE_SECRET"),
  # Opt the browser into the avbridge engine for Animezey MKV/HEVC.
  # Preferred path: lighter bundle, MIT, does not need
  # SharedArrayBuffer. The hook falls back to AVPlayer if init
  # fails (e.g. the runtime cannot decode HEVC via WebCodecs).
  feature_avbridge:
    RuntimeConfig.boolean!("FEATURE_AVBRIDGE", get_env.("FEATURE_AVBRIDGE"), false),
  # Opt the browser into the h265web.js engine for Animezey MKV/HEVC
  # content. Alternate GPU path; needs SAB + COOP+COEP headers to
  # actually run multi-threaded decode (without them the SDK boots
  # but the AudioContext/decoder pipeline never starts). Off by
  # default; flip when the headers are wired.
  feature_h265web: RuntimeConfig.boolean!("FEATURE_H265WEB", get_env.("FEATURE_H265WEB"), false)

config :streamix,
  player_lifecycle_logs:
    RuntimeConfig.boolean!(
      "PLAYER_LIFECYCLE_LOGS",
      get_env.("PLAYER_LIFECYCLE_LOGS"),
      false
    )

# API Keys for TV app and external clients
# Comma-separated list of valid API keys
api_keys = RuntimeConfig.csv(get_env.("API_KEYS"))

if config_env() == :prod and api_keys == [] do
  raise "API_KEYS must contain at least one key in production"
end

config :streamix, :api_keys, api_keys

# CORS configuration
# Comma-separated list of allowed origins, or "*" for development
cors_origins =
  case get_env.("CORS_ORIGINS") do
    nil ->
      # Default: in prod use PHX_HOST, in dev allow localhost
      if config_env() == :prod do
        host = get_env.("PHX_HOST") || "example.com"
        ["https://#{host}"]
      else
        [
          "http://localhost:4000",
          "http://127.0.0.1:4000",
          # Vite Frontend
          "http://localhost:5173"
        ]
      end

    "*" ->
      # Explicitly allow all (not recommended for production)
      if config_env() == :prod do
        raise "CORS wildcard '*' is not allowed in production!"
      else
        :all
      end

    origins ->
      RuntimeConfig.csv(origins)
  end

config :streamix, :cors, origins: cors_origins

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/streamix start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if config_env() != :test and
     RuntimeConfig.boolean!("PHX_SERVER", get_env.("PHX_SERVER"), false) do
  config :streamix, StreamixWeb.Endpoint, server: true
end

# Test keeps the fixed port from config/test.exs (4002) so the suite can
# run alongside a dev server on 4000 — this stanza would otherwise
# deep-merge port 4000 over it.
if config_env() != :test do
  config :streamix, StreamixWeb.Endpoint,
    http: [
      port: RuntimeConfig.integer!("PORT", get_env.("PORT"), 4_000, min: 1, max: 65_535)
    ]
end

if config_env() == :prod do
  # Production-only tuning for the Repo (pool, queue timings, ssl, etc).
  # Base `url` and `socket_options` are set above for all environments.
  config :streamix, Streamix.Repo,
    pool_size: RuntimeConfig.integer!("POOL_SIZE", get_env.("POOL_SIZE"), 20, min: 1),
    # Tighter queue_target — used to be 5 s which let a single saturated
    # sync worker swallow web request connections for the full 5 s
    # before DBConnection started returning errors. 2 s is closer to a
    # human-perceptible threshold; queue_interval stays generous (5 s)
    # so the moving-average smooths over sync bursts.
    queue_target: 2_000,
    queue_interval: 5_000

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :streamix, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Parse allowed WebSocket origins from env or use host
  check_origin =
    case System.get_env("WEBSOCKET_ORIGINS") do
      nil -> ["//#{host}", "//localhost"]
      origins -> RuntimeConfig.csv(origins)
    end

  # LiveView signing salt - generate with: mix phx.gen.secret 32
  live_view_signing_salt =
    System.get_env("LIVE_VIEW_SIGNING_SALT") ||
      raise """
      environment variable LIVE_VIEW_SIGNING_SALT is missing.
      You can generate one by calling: mix phx.gen.secret 32
      """

  config :streamix, StreamixWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: RuntimeConfig.integer!("PORT", System.get_env("PORT"), 4_000, min: 1, max: 65_535),
      # Bandit performance tuning
      thousand_island_options: [
        transport_options: [keepalive: true]
      ],
      http_options: [
        response_encodings: [:zstd, :gzip, :deflate]
      ]
    ],
    check_origin: check_origin,
    secret_key_base: secret_key_base,
    live_view: [signing_salt: live_view_signing_salt]

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :streamix, StreamixWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :streamix, StreamixWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :streamix, Streamix.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end

# Roll out complete-set canonical browsing explicitly; tests exercise the new path.
config :streamix,
       :canonical_visible_snapshots,
       RuntimeConfig.boolean!(
         "CANONICAL_VISIBLE_SNAPSHOTS",
         get_env.("CANONICAL_VISIBLE_SNAPSHOTS"),
         config_env() == :test
       )
