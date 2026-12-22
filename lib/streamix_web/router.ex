defmodule StreamixWeb.Router do
  use StreamixWeb, :router

  alias Streamix.PublicUrls

  import StreamixWeb.UserAuth

  # E2E tests with Playwright need the sandbox hook to run *before* UserAuth,
  # which does DB queries. In prod this resolves to `[]`.
  @sandbox_on_mount if Application.compile_env(:streamix, :sql_sandbox),
                      do: [StreamixWeb.OnMount.LiveAcceptance],
                      else: []

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {StreamixWeb.Layouts, :root}
    plug :protect_from_forgery

    # Security headers (CSP is handled by CSPNonce plug)
    plug :put_secure_browser_headers, %{
      "x-frame-options" => "SAMEORIGIN",
      "x-content-type-options" => "nosniff",
      "x-permitted-cross-domain-policies" => "none",
      "referrer-policy" => "strict-origin-when-cross-origin"
    }

    # Dynamic CSP with nonces for script security
    plug StreamixWeb.Plugs.CSPNonce

    plug :fetch_current_scope_for_user
    plug StreamixWeb.Plugs.Locale
    plug :put_early_hints
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug StreamixWeb.Plugs.CORS
  end

  # Prometheus metrics scrape pipeline — plain text, no JSON/HTML parsing.
  pipeline :metrics do
    plug :accepts, ["text"]
    plug StreamixWeb.Plugs.MetricsAuth
  end

  # Rate-limited API pipeline for sensitive endpoints
  pipeline :api_rate_limited do
    plug :accepts, ["json"]
    plug StreamixWeb.Plugs.CORS
    # 60 requests per minute per IP for stream proxy
    plug StreamixWeb.Plugs.RateLimit, name: :api_rate_limited, limit: 60, period: 60_000
  end

  # HLS requests include playlists, audio, keys and segments. The generic
  # stream-proxy limit is too low for normal adaptive playback.
  pipeline :embedplay_stream do
    plug StreamixWeb.Plugs.CORS
    plug StreamixWeb.Plugs.RateLimit, name: :embedplay_stream, limit: 1200, period: 60_000
  end

  # The Xtream media gateway answers one request per playlist, key and
  # segment, so it gets the same HLS-sized bucket.
  pipeline :media_stream do
    plug StreamixWeb.Plugs.CORS
    plug StreamixWeb.Plugs.RateLimit, name: :media_stream, limit: 1200, period: 60_000
  end

  # Public diagnostic beacons can't authenticate because `sendBeacon()` can't
  # attach the app's custom headers. Give them a separate, intentionally small
  # bucket so they can't flood logs or consume the stream-proxy allowance.
  pipeline :internal_diag_rate_limited do
    plug :accepts, ["json"]
    plug StreamixWeb.Plugs.CORS
    plug StreamixWeb.Plugs.RateLimit, name: :internal_diag_rate_limited, limit: 6, period: 60_000
  end

  # The player reports a finished playback session with sendBeacon() when the
  # page goes away, because a LiveView push at that moment is lost with the
  # socket. A beacon carries the session cookie but no custom header, so the
  # CSRF token travels in the JSON body.
  pipeline :session_beacon do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :fetch_current_scope_for_user
    plug StreamixWeb.Plugs.RateLimit, name: :session_beacon, limit: 30, period: 60_000
  end

  # The stream proxy answers every range request a player makes, including a
  # household's several devices behind one address. It only serves signed
  # stream tokens, so this bucket guards against floods, not ordinary viewing.
  pipeline :stream_proxy do
    plug :accepts, ["json"]
    plug StreamixWeb.Plugs.CORS
    plug StreamixWeb.Plugs.RateLimit, name: :stream_proxy, limit: 600, period: 60_000
  end

  # WebVTT is not part of Plug's default MIME registry, so the generic
  # JSON API pipeline rejects the player's `Accept: text/vtt` with 406.
  pipeline :subtitle_rate_limited do
    plug StreamixWeb.Plugs.CORS
    plug StreamixWeb.Plugs.RateLimit, name: :subtitle_rate_limited, limit: 60, period: 60_000
  end

  # Torrent endpoints serve both JSON status and media bytes. Keep session
  # authentication without the browser pipeline's HTML-only Accept check.
  pipeline :authenticated_stream do
    plug :fetch_session
    plug :fetch_live_flash
    plug :protect_from_forgery
    plug :fetch_current_scope_for_user
  end

  # Strict rate limiting for password-handling auth endpoints. Kept
  # tight to blunt credential-stuffing: five attempts per minute per IP
  # is enough for a human who mistyped and far too few for a bot.
  pipeline :auth_rate_limited do
    plug StreamixWeb.Plugs.RateLimit, name: :auth_rate_limited, limit: 5, period: 60_000
  end

  # Looser pipeline for token-lookup endpoints (`/auth/me`, `/auth/logout`).
  # These don't process credentials — they only inspect the caller's
  # existing Bearer token — so they were being unfairly penalised by
  # the login bucket (5/min tripped on hot reloads and screens that
  # re-mount more than once a minute). 60/min gives clients room to
  # refresh aggressively without opening a brute-force window.
  pipeline :auth_session_rate_limited do
    plug StreamixWeb.Plugs.RateLimit, name: :auth_session_rate_limited, limit: 60, period: 60_000
  end

  # Protected API pipeline with rate limiting and API key auth
  pipeline :api_v1 do
    plug :accepts, ["json"]
    plug StreamixWeb.Plugs.CORS
    plug OpenApiSpex.Plug.PutApiSpec, module: StreamixWeb.Api.V1.OpenApi
    # 360 requests per minute per IP. The TV app fires dozens of catalog
    # calls per screen (categories + grids + EPG), so 120/min tripped on
    # ordinary navigation; 360 covers ~12 screen changes a minute while
    # still stopping bulk catalog scraping. Households share one IP, so
    # don't tighten this without per-user keying.
    plug StreamixWeb.Plugs.RateLimit, name: :api_v1, limit: 360, period: 60_000
    plug StreamixWeb.Plugs.ApiKeyAuth
  end

  pipeline :api_docs do
    plug :accepts, ["json"]
    plug StreamixWeb.Plugs.CORS
    plug OpenApiSpex.Plug.PutApiSpec, module: StreamixWeb.Api.V1.OpenApi
  end

  pipeline :api_docs_ui do
    plug :accepts, ["html"]

    plug :put_secure_browser_headers, %{
      "content-security-policy" => "default-src 'self'",
      "x-frame-options" => "SAMEORIGIN",
      "x-content-type-options" => "nosniff",
      "x-permitted-cross-domain-policies" => "none",
      "referrer-policy" => "strict-origin-when-cross-origin"
    }

    plug StreamixWeb.Plugs.CSPNonce
    plug OpenApiSpex.Plug.PutApiSpec, module: StreamixWeb.Api.V1.OpenApi
  end

  # Health check endpoint
  scope "/api", StreamixWeb do
    pipe_through :api

    get "/health", HealthController, :index
    get "/health/ready", HealthController, :ready
    post "/billing/webhooks/stripe", BillingWebhookController, :stripe
  end

  # Client-side diagnostic beacon. Fired by app.js when the home skeleton
  # stays visible >8s. It remains unauthenticated because sendBeacon() can't
  # set custom headers, but has a dedicated rate-limit bucket.
  scope "/api", StreamixWeb do
    pipe_through :internal_diag_rate_limited

    post "/internal/home-stuck", InternalDiagController, :home_stuck
  end

  scope "/api", StreamixWeb do
    pipe_through :session_beacon

    post "/qoe/beacon", QoeBeaconController, :create
  end

  # Authenticated stream proxy for torrent-backed content. The
  # rqbit sidecar URL is internal — this controller is the only way a
  # browser is allowed to reach it, and `:require_authenticated_user`
  # gates that surface.
  scope "/api", StreamixWeb do
    pipe_through [:authenticated_stream, :require_authenticated_user]

    get "/stream/torrent/:info_hash/status", TorrentStreamController, :status
    get "/stream/torrent/:info_hash", TorrentStreamController, :stream
    get "/stream/torrent/:info_hash/:file_idx", TorrentStreamController, :stream
  end

  scope "/api/stream/embedplay", StreamixWeb do
    pipe_through :embedplay_stream

    options "/master.m3u8", EmbedplayStreamController, :options
    get "/master.m3u8", EmbedplayStreamController, :master
    head "/master.m3u8", EmbedplayStreamController, :master
    options "/video.mp4", EmbedplayStreamController, :options
    get "/video.mp4", EmbedplayStreamController, :video
    head "/video.mp4", EmbedplayStreamController, :video
    options "/:session_id/:resource_id", EmbedplayStreamController, :options
    get "/:session_id/:resource_id", EmbedplayStreamController, :resource
    head "/:session_id/:resource_id", EmbedplayStreamController, :resource
  end

  # Xtream movies and episodes stored as `m3u8`: an HLS gateway whose
  # playlists reference only opaque, token-authorized resource URLs.
  scope "/api/stream/hls", StreamixWeb do
    pipe_through :media_stream

    options "/master.m3u8", XtreamHlsController, :options
    get "/master.m3u8", XtreamHlsController, :master
    head "/master.m3u8", XtreamHlsController, :master
    options "/:session_id/:resource_id", XtreamHlsController, :options
    get "/:session_id/:resource_id", XtreamHlsController, :resource
    head "/:session_id/:resource_id", XtreamHlsController, :resource
  end

  # Progressive VOD of `direct_client_playback` providers: after token
  # authorization the client is redirected to the CDN URL resolved here.
  # The suffix names the container, so players pick a progressive engine.
  scope "/api/stream/vod", StreamixWeb do
    pipe_through :media_stream

    options "/direct.:ext", XtreamDirectController, :options
    get "/direct.:ext", XtreamDirectController, :show
    head "/direct.:ext", XtreamDirectController, :show
  end

  # Stream proxy - public access for video streaming (rate limited)
  scope "/api", StreamixWeb do
    pipe_through :stream_proxy

    # Handle CORS preflight for AVPlayer fetch()
    options "/stream/proxy", StreamController, :options
    get "/stream/proxy", StreamController, :proxy
    head "/stream/proxy", StreamController, :proxy
  end

  scope "/api", StreamixWeb do
    pipe_through :api_rate_limited

    # Resolve-only endpoint — used by the gindex.mahina.fun nginx
    # reverse proxy to translate a signed token into the upstream
    # `download.aspx` URL without ever streaming bytes through the
    # BEAM. Authenticated by the X-Internal-Auth header
    # (:animezey_resolve_secret), so the public rate-limited pipeline
    # is fine — unauthenticated callers get a 401 and never see a
    # resolution.
    get "/stream/resolve", StreamController, :resolve

    # GIndex track enumeration. Server-side ffprobe cache replaces the
    # client-side "spawn a 2nd AVPlayer to enumerate" hack. Anonymous,
    # rate-limited — payload is purely informational (track index +
    # language + codec name). Choki content uses hls.js for runtime
    # enumeration and never hits this.
    get "/gindex-tracks/:type/:id", Api.V1.GindexTracksController, :show
  end

  # External subtitles (WebVTT) by IMDb id — anonymous + rate-limited.
  # Kept outside the JSON-only pipeline so `Accept: text/vtt` reaches
  # the controller instead of being rejected with 406.
  scope "/api", StreamixWeb do
    pipe_through :subtitle_rate_limited

    get "/subtitles/:imdb_id", Api.V1.SubtitlesController, :show
  end

  # Credential-handling routes: tight bucket to discourage brute-force.
  scope "/api/v1/auth", StreamixWeb.Api.V1 do
    pipe_through [:api, :auth_rate_limited]

    post "/register", AuthController, :register
    post "/login", AuthController, :login
  end

  # Token-lookup routes: loose bucket so client re-mounts, hot reloads
  # and multi-screen flows don't get throttled on their own session
  # checks.
  scope "/api/v1/auth", StreamixWeb.Api.V1 do
    pipe_through [:api, :auth_session_rate_limited]

    post "/logout", AuthController, :logout
    get "/me", AuthController, :me
  end

  # One catch-all route lets the CORS plug answer preflight for every v1
  # endpoint, including auth and user-scoped resources. Without a matching
  # OPTIONS route Phoenix returns 404 before a controller can be reached.
  scope "/api/v1", StreamixWeb.Api.V1 do
    pipe_through :api

    options "/*path", OptionsController, :preflight
  end

  scope "/api/v1" do
    pipe_through :api_docs

    get "/openapi.json", OpenApiSpex.Plug.RenderSpec, []
  end

  scope "/api/v1" do
    pipe_through :api_docs_ui

    get "/docs", OpenApiSpex.Plug.SwaggerUI,
      path: "/api/v1/openapi.json",
      csp_nonce_assign_key: :csp_nonce
  end

  # Protected catalog API for TV app and other clients
  scope "/api/v1", StreamixWeb.Api.V1 do
    pipe_through :api_v1

    get "/catalog/featured", CatalogController, :featured
    # One-shot home aggregator: featured + trending + recent + top-rated
    # for both movies and series, computed concurrently. Collapses the
    # TV app's cold-start fan-out of five parallel requests into one
    # round trip.
    get "/catalog/home", CatalogController, :home
    get "/catalog/trending", CatalogController, :trending
    get "/catalog/recent", CatalogController, :recent
    get "/catalog/top-rated", CatalogController, :top_rated
    get "/catalog/providers", CatalogController, :providers
    get "/catalog/movies", CatalogController, :movies
    get "/catalog/movies/:id", CatalogController, :show_movie
    get "/catalog/series", CatalogController, :series
    get "/catalog/series/:id", CatalogController, :show_series
    # Short dramas ("[Reels]" provider categories merged across providers).
    get "/catalog/reels", ReelsController, :index
    get "/catalog/reels/categories", ReelsController, :categories
    get "/catalog/episodes/:id", CatalogController, :show_episode
    # Equivalent playable copies of one title (source picker / failover).
    get "/catalog/movies/:id/sources", CatalogController, :movie_sources
    get "/catalog/series/:id/sources", CatalogController, :series_sources
    get "/catalog/episodes/:id/sources", CatalogController, :episode_sources
    get "/catalog/games", CatalogController, :games
    get "/catalog/channels", CatalogController, :channels
    get "/catalog/channels/:id", CatalogController, :show_channel
    get "/catalog/categories", CatalogController, :categories
    get "/catalog/search", CatalogController, :search
    # Autocomplete/typeahead endpoint. Cheaper payload than /search,
    # tuned for per-keystroke calls from a TV remote.
    get "/catalog/suggest", CatalogController, :suggest

    # Provider health surface — TV clients use this to render a
    # "upstream offline" banner without confusing it with session
    # errors.
    get "/providers/status", StatusController, :index

    # Image proxy+resize for TV/mobile clients — replaces wsrv.nl.
    get "/catalog/images/resize", ImageResizeController, :resize

    # Stream URLs for TV app
    get "/catalog/movies/:id/stream", CatalogController, :movie_stream
    get "/catalog/episodes/:id/stream", CatalogController, :episode_stream
    get "/catalog/channels/:id/stream", CatalogController, :channel_stream

    # Semantic search API
    get "/search/movies", SearchController, :movies
    get "/search/series", SearchController, :series
    get "/search/similar/:collection/:id", SearchController, :similar
    get "/search/status", SearchController, :status
    get "/search/info", SearchController, :info

    # Recommendations API
    scope "/recommendations" do
      get "/", RecommendationsController, :index
      get "/similar/:id", RecommendationsController, :similar
      get "/channels", RecommendationsController, :channels
      get "/insights", RecommendationsController, :insights
      post "/refresh", RecommendationsController, :refresh
    end

    # Favorites API (Bearer token auth in controller)
    get "/favorites", FavoritesController, :index
    post "/favorites", FavoritesController, :create
    post "/favorites/toggle", FavoritesController, :toggle
    post "/favorites/sync", FavoritesController, :sync
    delete "/favorites/:type/:content_id", FavoritesController, :delete

    # Watch History API (Bearer token auth in controller)
    get "/history", HistoryController, :index
    post "/history", HistoryController, :upsert
    delete "/history/:id", HistoryController, :delete

    # EPG API
    get "/epg/programs", EpgController, :programs
    get "/epg/now", EpgController, :now

    # Telemetry API (Bearer token auth in controller)
    post "/telemetry/playback", TelemetryController, :ingest

    # Providers API (Bearer token auth in controller)
    get "/providers", ProvidersController, :index
    post "/providers", ProvidersController, :create
    delete "/providers/:id", ProvidersController, :delete
    post "/providers/:id/sync", ProvidersController, :sync
  end

  # Service worker — served from a controller (instead of Plug.Static)
  # so the response carries a per-release `CACHE_VERSION` token. The
  # browser's SW update protocol only fires when the registered
  # script differs byte-by-byte from the on-disk one, so this is what
  # un-pins users from a stale cache after a deploy.
  scope "/", StreamixWeb do
    get "/manifest.json", ManifestController, :show
    get "/sw.js", ServiceWorkerController, :show
  end

  # Public routes - landing page only
  scope "/", StreamixWeb do
    pipe_through :browser

    get "/tv/apk", TvDownloadController, :apk
    get "/tv/wgt", TvDownloadController, :wgt

    # PWA share target (manifest.json share_target) — lands shared
    # titles/links on search.
    get "/share", ShareController, :index

    live_session :public,
      on_mount:
        @sandbox_on_mount ++
          [
            {StreamixWeb.UserAuth, :mount_current_scope},
            StreamixWeb.OnMount.Locale,
            StreamixWeb.OnMount.ProviderHealth,
            StreamixWeb.OnMount.ThemeEvents,
            StreamixWeb.OnMount.ClientTelemetry
          ],
      layout: {StreamixWeb.Layouts, :app} do
      live "/", HomeLive, :index
      live "/plans", PlansLive, :index
      live "/tv", TvLive, :index
    end
  end

  # Guest-only routes (redirect if logged in)
  scope "/", StreamixWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    live_session :guest,
      on_mount:
        @sandbox_on_mount ++
          [
            {StreamixWeb.UserAuth, :redirect_if_authenticated},
            StreamixWeb.OnMount.Locale,
            StreamixWeb.OnMount.ThemeEvents,
            StreamixWeb.OnMount.ClientTelemetry
          ],
      layout: {StreamixWeb.Layouts, :auth} do
      live "/login", User.LoginLive, :new
      live "/register", User.RegisterLive, :new
    end
  end

  # Rate-limited login endpoint (separate scope for pipeline)
  scope "/", StreamixWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated, :auth_rate_limited]

    post "/login", UserSessionController, :create
  end

  # Authenticated routes
  scope "/", StreamixWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :authenticated,
      on_mount:
        @sandbox_on_mount ++
          [
            {StreamixWeb.UserAuth, :require_authenticated},
            StreamixWeb.OnMount.Locale,
            StreamixWeb.OnMount.ProviderHealth,
            StreamixWeb.OnMount.ThemeEvents,
            StreamixWeb.OnMount.ClientTelemetry
          ],
      layout: {StreamixWeb.Layouts, :app} do
      live "/home", HomeLive, :index
      live "/settings", User.SettingsLive, :index
      live "/billing", BillingLive, :index
      live "/search", SearchLive, :index
      live "/stations", StationsLive, :index
      live "/stations/:slug", StationsLive, :tune
      live "/guide", Content.GuideLive, :index

      # Global catalog (uses system global provider)
      live "/browse", Content.LiveChannelsLive, :index
      live "/browse/movies", Content.MoviesLive, :index
      live "/browse/movies/:id", Content.MovieDetailLive, :show
      live "/browse/series", Content.SeriesLive, :index
      live "/browse/series/:id", Content.SeriesDetailLive, :show
      live "/browse/series/:series_id/episode/:id", Content.EpisodeDetailLive, :show
      live "/browse/animes", Gindex.AnimeLive, :index
      # Short dramas: series in providers' `[Reels] ...` categories
      live "/browse/reels", Content.ReelsLive, :index

      # Dedicated torrent aggregator screen
      live "/torrent", TorrentLive, :index

      # User's personal providers (settings area)
      live "/providers", Providers.ProviderListLive, :index
      live "/providers/new", Providers.ProviderListLive, :new
      live "/providers/:provider_id", Content.LiveChannelsLive, :show
      live "/providers/:provider_id/edit", Providers.ProviderListLive, :edit

      # VOD content browsing (user's providers)
      live "/providers/:provider_id/movies", Content.MoviesLive, :index
      live "/providers/:provider_id/movies/:id", Content.MovieDetailLive, :show
      live "/providers/:provider_id/series", Content.SeriesLive, :index
      live "/providers/:provider_id/series/:id", Content.SeriesDetailLive, :show

      live "/providers/:provider_id/series/:series_id/episode/:id",
           Content.EpisodeDetailLive,
           :show

      # User content
      live "/favorites", FavoritesLive, :index
      live "/history", HistoryLive, :index

      # GIndex content (GDrive)
      get "/gindex/movies", __MODULE__, :redirect_gindex_movies, alias: false
      live "/gindex/movies/:id", Gindex.MovieDetailLive, :show
      live "/gindex/series/:id", Gindex.SeriesDetailLive, :show
      live "/gindex/animes/:id", Gindex.AnimeDetailLive, :show

      # Watch Party
      live "/party", WatchPartyLive.Index, :index
      live "/party/new/:type/:id", WatchPartyLive.New, :new
      live "/party/:invite_code", WatchPartyLive.Join, :join
    end

    # Player with fullscreen layout (requires auth)
    live_session :authenticated_player,
      on_mount:
        @sandbox_on_mount ++
          [
            {StreamixWeb.UserAuth, :require_authenticated},
            StreamixWeb.OnMount.Locale,
            StreamixWeb.OnMount.ThemeEvents,
            StreamixWeb.OnMount.ClientTelemetry
          ],
      layout: {StreamixWeb.Layouts, :player} do
      live "/watch/:type/:id", PlayerLive, :show
      live "/party/:invite_code/watch", WatchPartyLive.Show, :show
    end

    # Admin panel (requires admin role)
    live_session :admin,
      on_mount:
        @sandbox_on_mount ++
          [
            {StreamixWeb.UserAuth, :require_authenticated},
            StreamixWeb.OnMount.Locale,
            {StreamixWeb.UserAuth, :require_admin},
            StreamixWeb.OnMount.ThemeEvents,
            StreamixWeb.OnMount.ClientTelemetry
          ],
      layout: {StreamixWeb.Layouts, :app} do
      live "/admin", Admin.DashboardLive, :index
      live "/admin/plans", Admin.PlansLive, :index
      live "/admin/plans/new", Admin.PlanFormLive, :new
      live "/admin/plans/:id", Admin.PlanFormLive, :edit
      live "/admin/billing", Admin.BillingLive, :index
      live "/admin/users", Admin.UsersLive, :index
      live "/admin/users/:id", Admin.UserEditLive, :edit
    end

    delete "/logout", UserSessionController, :delete
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:streamix, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: StreamixWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  if Application.compile_env(:streamix, :env) == :test do
    forward "/__playwright__/media", StreamixWeb.PlaywrightMediaFixture.MediaPlug
  end

  # Prometheus metrics scrape endpoint — protected by basic auth via
  # METRICS_USER / METRICS_PASSWORD env (or :metrics_auth config).
  scope "/", StreamixWeb do
    pipe_through :metrics
    get "/metrics", MetricsController, :scrape
  end

  # This legacy catalog entrypoint needs only the authenticated browser pipeline,
  # not a mounted LiveView. Keep its 302 and optional search query.
  @impl Plug
  def call(conn, :redirect_gindex_movies) do
    path =
      case conn.params["search"] do
        search when is_binary(search) and search != "" ->
          "/browse/movies?source=gindex&" <> URI.encode_query(search: search)

        _ ->
          "/browse/movies?source=gindex"
      end

    Phoenix.Controller.redirect(conn, to: path)
  end

  def call(conn, opts), do: super(conn, opts)

  # Only player requests benefit from opening the stream-proxy connection.
  # Sending this on login/catalog pages paid a TCP+TLS handshake that those
  # pages never used. Keep the hint authenticated as well, so a redirect to
  # login does not touch the media origin.
  defp put_early_hints(
         %{assigns: %{current_scope: %{user: user}}, request_path: path} = conn,
         _opts
       )
       when not is_nil(user) do
    if player_path?(path), do: put_stream_proxy_hint(conn), else: conn
  end

  defp put_early_hints(conn, _opts), do: conn

  defp player_path?("/watch/" <> _rest), do: true
  defp player_path?("/party/" <> rest), do: String.ends_with?(rest, "/watch")
  defp player_path?(_path), do: false

  defp put_stream_proxy_hint(conn) do
    proxy = PublicUrls.stream_proxy()
    link = "<#{proxy}>; rel=preconnect; crossorigin"

    # Best-effort: a noop on adapters that don't implement inform/3.
    try do
      Plug.Conn.inform(conn, 103, [{"link", link}])
    rescue
      _ -> :ok
    catch
      _, _ -> :ok
    end

    Plug.Conn.put_resp_header(conn, "link", link)
  end
end
