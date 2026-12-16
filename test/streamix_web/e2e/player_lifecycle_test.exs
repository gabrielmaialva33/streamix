defmodule StreamixWeb.E2E.PlayerLifecycleTest do
  @moduledoc """
  Browser-level coverage for player lifecycle behavior that is hard to
  validate with static LiveView tests.

  The media element is stubbed before app JS runs so the test
  stays deterministic and does not depend on upstream IPTV availability.
  Run with:

      mix test --include playwright test/streamix_web/e2e/player_lifecycle_test.exs
  """

  @playwright_browser (case System.get_env("PLAYWRIGHT_BROWSER") do
                         "chromium" -> :chromium
                         "firefox" -> :firefox
                         "webkit" -> :webkit
                         _ -> :webkit
                       end)

  use PhoenixTest.Playwright.Case,
    async: false,
    browser: @playwright_browser,
    browser_pool: false

  use StreamixWeb, :verified_routes

  @moduletag :playwright

  setup {StreamixWeb.PlaywrightSupport, :register_context_cleanup}

  import Phoenix.ConnTest, only: [build_conn: 0, get: 2]
  import Streamix.AccountsFixtures
  import Streamix.IptvFixtures
  import StreamixWeb.ConnCase, only: [log_in_user: 2]

  alias PlaywrightEx.BrowserContext
  alias StreamixWeb.Helpers.ClientStorage

  setup do
    {:ok, server} =
      start_supervised(
        {Bandit,
         plug: __MODULE__.MediaStub, scheme: :http, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    %{media_origin: "http://127.0.0.1:#{port}"}
  end

  test "resumes VOD before play and keeps the gesture chrome on iOS WebKit", %{
    conn: session,
    media_origin: media_origin
  } do
    user = user_fixture()
    provider = provider_fixture(user, %{is_active: true, url: media_origin})
    movie = movie_fixture(provider, %{container_extension: "mp4", stream_id: 9_001})

    session
    |> install_authenticated_cookie(user)
    |> install_media_probe(user, movie.id)
    |> visit(~p"/watch/movie/#{movie.id}")
    |> assert_has("body .phx-connected #video-player-container")
    |> assert_player_resumed_once()
  end

  @mobile_portrait_opts [
                          viewport: %{width: 390, height: 844},
                          device_scale_factor: 3.0,
                          service_workers: "block"
                        ] ++
                          if(@playwright_browser == :firefox,
                            do: [],
                            else: [is_mobile: true]
                          )

  @tag browser_context_opts: @mobile_portrait_opts
  test "keeps touch controls reachable in iPhone portrait", %{
    conn: session,
    media_origin: media_origin
  } do
    session
    |> open_mobile_player(media_origin)
    |> assert_mobile_controls_fit(390, 844)
  end

  @tag browser_context_opts: @mobile_portrait_opts
  test "keeps the screen awake only while portrait playback is active", %{
    conn: session,
    media_origin: media_origin
  } do
    session
    |> open_mobile_player(media_origin)
    |> assert_playback_system_lifecycle()
  end

  @mobile_landscape_opts [
                           viewport: %{width: 844, height: 390},
                           device_scale_factor: 3.0,
                           service_workers: "block"
                         ] ++
                           if(@playwright_browser == :firefox,
                             do: [],
                             else: [is_mobile: true]
                           )

  @tag browser_context_opts: @mobile_landscape_opts
  test "keeps touch controls reachable in iPhone landscape", %{
    conn: session,
    media_origin: media_origin
  } do
    session
    |> open_mobile_player(media_origin)
    |> assert_mobile_controls_fit(844, 390)
  end

  defp open_mobile_player(session, media_origin) do
    user = user_fixture()
    provider = provider_fixture(user, %{is_active: true, url: media_origin})
    movie = movie_fixture(provider, %{container_extension: "mp4"})

    session
    |> install_authenticated_cookie(user)
    |> install_media_probe(user, movie.id)
    |> visit(~p"/watch/movie/#{movie.id}")
    |> assert_has("body .phx-connected #video-player-container")
  end

  defp install_authenticated_cookie(session, user) do
    cookie =
      build_conn()
      |> log_in_user(user)
      |> get(~p"/browse/movies")
      |> Map.fetch!(:resp_cookies)
      |> Map.fetch!("_streamix_key")

    PhoenixTest.Playwright.unwrap(session, fn %{context_id: context_id} ->
      {:ok, _} =
        BrowserContext.add_cookies(context_id,
          timeout: 5_000,
          cookies: [
            %{
              "name" => "_streamix_key",
              "value" => cookie.value,
              "url" => StreamixWeb.Endpoint.url(),
              "httpOnly" => true,
              "sameSite" => "Lax"
            }
          ]
        )
    end)
  end

  defp install_media_probe(session, user, content_id) do
    # Saved positions are namespaced by account and entity (v2 keys); a bare
    # content id is legacy data the player discards.
    storage_key =
      "v2:#{ClientStorage.scope(%{user: user})}:movie:#{content_id}"

    source = """
    (() => {
      const storageKey = #{Jason.encode!(storage_key)};
      window.__streamixLazyHookDiagnostics = true;
      const positions = {};
      positions[storageKey] = {time: 25, duration: 120, timestamp: Date.now()};
      localStorage.setItem("streamix_playback_positions_v2", JSON.stringify(positions));

      Object.defineProperty(navigator, "userAgent", {
        value: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
        configurable: true
      });
      Object.defineProperty(navigator, "platform", {value: "iPhone", configurable: true});
      Object.defineProperty(navigator, "maxTouchPoints", {value: 5, configurable: true});

      // Spoofing an iPhone user agent does not change the host browser's
      // MediaCapabilities implementation. Keep this native-playback scenario
      // deterministic across Chromium, Firefox, and WebKit.
      const decodingInfo = async () => ({
        supported: true,
        smooth: true,
        powerEfficient: true
      });

      if (navigator.mediaCapabilities) {
        Object.defineProperty(navigator.mediaCapabilities, "decodingInfo", {
          value: decodingInfo,
          configurable: true
        });
      } else {
        Object.defineProperty(navigator, "mediaCapabilities", {
          value: {decodingInfo},
          configurable: true
        });
      }

      const probe = window.__streamixPlayerProbe = {
        events: [],
        playCalls: 0,
        loadCalls: 0,
        currentTime: 0,
        wakeLockRequests: [],
        wakeLockReleases: 0,
        mediaPlaybackState: "none",
        mediaPlaybackStates: [],
        mediaPositions: []
      };

      Object.defineProperty(navigator, "wakeLock", {
        configurable: true,
        value: {
          async request(type) {
            const sentinel = new EventTarget();
            let released = false;

            Object.defineProperty(sentinel, "released", {
              configurable: true,
              get: () => released
            });

            sentinel.release = async () => {
              if (released) return;
              released = true;
              probe.wakeLockReleases += 1;
              sentinel.dispatchEvent(new Event("release"));
            };

            probe.wakeLockRequests.push(type);
            return sentinel;
          }
        }
      });

      const mediaActions = new Map();
      const mediaSession = {
        metadata: null,
        setActionHandler(action, handler) {
          mediaActions.set(action, handler);
        },
        setPositionState(state) {
          probe.mediaPositions.push(state || null);
        }
      };

      Object.defineProperty(mediaSession, "playbackState", {
        configurable: true,
        get: () => probe.mediaPlaybackState,
        set(value) {
          probe.mediaPlaybackState = value;
          probe.mediaPlaybackStates.push(value);
        }
      });

      Object.defineProperty(navigator, "mediaSession", {
        configurable: true,
        value: mediaSession
      });

      Object.defineProperty(HTMLMediaElement.prototype, "src", {
        configurable: true,
        get() {
          return this.__streamixSrc || "";
        },
        set(value) {
          this.__streamixSrc = value;
        }
      });

      Object.defineProperty(HTMLMediaElement.prototype, "currentTime", {
        configurable: true,
        get() {
          return this.__streamixCurrentTime || 0;
        },
        set(value) {
          const time = Number(value) || 0;
          this.__streamixCurrentTime = time;
          window.__streamixPlayerProbe.currentTime = time;
          window.__streamixPlayerProbe.events.push(`seek:${time}`);
          queueMicrotask(() => {
            this.dispatchEvent(new Event("seeked"));
            this.dispatchEvent(new Event("timeupdate"));
          });
        }
      });

      Object.defineProperty(HTMLMediaElement.prototype, "duration", {
        configurable: true,
        get() {
          return 120;
        }
      });

      Object.defineProperty(HTMLMediaElement.prototype, "readyState", {
        configurable: true,
        get() {
          return 4;
        }
      });

      // A zero width means "no picture" and moves the player to AVPlayer.
      Object.defineProperty(HTMLVideoElement.prototype, "videoWidth", {
        configurable: true,
        get() {
          return 1280;
        }
      });

      Object.defineProperty(HTMLMediaElement.prototype, "paused", {
        configurable: true,
        get() {
          return !this.__streamixPlaying;
        }
      });

      HTMLMediaElement.prototype.canPlayType = () => "probably";
      HTMLMediaElement.prototype.load = function () {
        window.__streamixPlayerProbe.loadCalls += 1;
        this.dispatchEvent(new Event("loadedmetadata"));
        this.dispatchEvent(new Event("canplay"));
      };
      HTMLMediaElement.prototype.play = function () {
        this.__streamixPlaying = true;
        window.__streamixPlayerProbe.playCalls += 1;
        window.__streamixPlayerProbe.events.push(`play:${this.currentTime || 0}`);
        this.dispatchEvent(new Event("play"));
        this.dispatchEvent(new Event("loadedmetadata"));
        this.dispatchEvent(new Event("canplay"));
        this.dispatchEvent(new Event("playing"));
        this.dispatchEvent(new Event("timeupdate"));
        return Promise.resolve();
      };
      HTMLMediaElement.prototype.pause = function () {
        this.__streamixPlaying = false;
        this.dispatchEvent(new Event("pause"));
      };
    })();
    """

    PhoenixTest.Playwright.unwrap(session, fn %{context_id: context_id} ->
      {:ok, _} = BrowserContext.add_init_script(context_id, timeout: 5_000, source: source)
    end)
  end

  defp assert_player_resumed_once(session) do
    PhoenixTest.Playwright.evaluate(
      session,
      """
      () => new Promise((resolve, reject) => {
        const startedAt = Date.now();

        function snapshot() {
          const video = document.querySelector("#video-element");
          const container = document.querySelector("#video-player-container");
          const bottomControls = document.querySelector("#player-bottom-controls");
          const avMount = document.querySelector("#avplayer-mount");
          const probe = window.__streamixPlayerProbe || {};
          const hook = container && container.__videoPlayerHook;
          const orchestratorSnapshot = hook && hook.playbackOrchestrator
            ? hook.playbackOrchestrator.snapshot()
            : null;

          return {
            currentTime: video ? video.currentTime : 0,
            autoplay: video ? video.autoplay : true,
            preload: video ? video.getAttribute("preload") : null,
            pictureInPictureDisabled: video
              ? video.hasAttribute("disablepictureinpicture")
              : false,
            nativeControls: video ? video.controls : false,
            lifecycleLogs: container ? container.dataset.playerLifecycleLogs : null,
            bottomControlsHidden: bottomControls ? bottomControls.classList.contains("hidden") : false,
            videoCount: document.querySelectorAll("video").length,
            avChildren: avMount ? avMount.childElementCount : -1,
            nativeTouchControls: hook ? hook.nativeTouchControls : false,
            sessionId: hook ? hook.playbackSessionId : 0,
            destroyed: hook ? Boolean(hook._destroyed) : null,
            sourceType: hook ? String(hook.sourceType || "") : null,
            streamType: hook ? String(hook.currentStreamType || "") : null,
            currentUrlPresent: Boolean(hook && hook.currentUrl),
            mediaEngineId: hook && hook.mediaElementEngine ? String(hook.mediaElementEngine.id || "") : null,
            activeEngineId: orchestratorSnapshot ? orchestratorSnapshot.engineId : null,
            orchestratorPresent: Boolean(orchestratorSnapshot),
            usingAVPlayer: hook ? Boolean(hook.usingAVPlayer) : false,
            usingAvbridge: hook ? Boolean(hook.usingAvbridge) : false,
            usingH265web: hook ? Boolean(hook.usingH265web) : false,
            streamLoaderPresent: Boolean(hook && hook.streamLoader),
            playerState: orchestratorSnapshot ? orchestratorSnapshot.lifecycle.state : null,
            mediaCapability: hook ? hook.mediaCapabilityProfile : null,
            events: probe.events || [],
            playCalls: probe.playCalls || 0
          };
        }

        function check() {
          const state = snapshot();
          const seekIndex = state.events.indexOf("seek:25");
          const playIndex = state.events.indexOf("play:25");

          if (
            state.currentTime === 25 &&
            state.playCalls === 1 &&
            seekIndex !== -1 &&
            playIndex !== -1 &&
            seekIndex < playIndex &&
            !state.autoplay &&
            state.preload === "metadata" &&
            !state.pictureInPictureDisabled &&
            // An iPhone gets the same gesture chrome as every other device
            // (double tap to seek, pinch to fill), not Safari's inline controls.
            !state.nativeControls &&
            state.lifecycleLogs === "false" &&
            !state.nativeTouchControls &&
            !state.bottomControlsHidden &&
            state.videoCount === 1 &&
            state.avChildren === 0
          ) {
            resolve(state);
            return;
          }

          if (Date.now() - startedAt > 3000) {
            reject(new Error(`player did not reach expected lifecycle state: ${JSON.stringify(state)}`));
            return;
          }

          setTimeout(check, 50);
        }

        check();
      })
      """,
      [is_function: true, timeout: 4_000],
      fn state ->
        assert state["events"] == ["seek:25", "play:25"]
      end
    )
  end

  defp assert_playback_system_lifecycle(session) do
    PhoenixTest.Playwright.evaluate(
      session,
      """
      async () => {
        const waitFor = async (predicate, label) => {
          const deadline = performance.now() + 3000;

          while (!predicate() && performance.now() < deadline) {
            await new Promise((resolve) => setTimeout(resolve, 25));
          }

          if (!predicate()) throw new Error(`timed out waiting for ${label}`);
        };

        let probe;
        let video;
        let hook;

        await waitFor(() => {
          probe = window.__streamixPlayerProbe;
          video = document.getElementById("video-element");
          hook = document.getElementById("video-player-container")?.__videoPlayerHook;
          return Boolean(probe && video && hook);
        }, "player lifecycle probe");

        await waitFor(
          () => probe.wakeLockRequests.length === 1 && probe.mediaPlaybackState === "playing",
          "initial playback system state"
        );

        const activePosition = probe.mediaPositions.find(
          (state) => state && state.duration === 120 && state.position === 25 && state.playbackRate === 1
        );

        video.pause();
        await waitFor(
          () => probe.wakeLockReleases === 1 && probe.mediaPlaybackState === "paused",
          "pause release"
        );

        await video.play();
        await waitFor(
          () => probe.wakeLockRequests.length === 2 && probe.mediaPlaybackState === "playing",
          "resume acquisition"
        );

        hook.showPlaybackError("Erro terminal de teste");
        await waitFor(
          () => probe.wakeLockReleases === 2 && probe.mediaPlaybackState === "none",
          "terminal error cleanup"
        );

        return {
          activePosition,
          mediaPlaybackStates: probe.mediaPlaybackStates,
          mediaPlaybackState: probe.mediaPlaybackState,
          wakeLockRequests: probe.wakeLockRequests,
          wakeLockReleases: probe.wakeLockReleases
        };
      }
      """,
      [is_function: true, timeout: 5_000],
      fn state ->
        assert state["wakeLockRequests"] == ["screen", "screen"]
        assert state["wakeLockReleases"] == 2
        assert state["mediaPlaybackState"] == "none"
        assert state["activePosition"]["duration"] == 120
        assert state["activePosition"]["position"] == 25
        assert state["activePosition"]["playbackRate"] == 1
        assert "playing" in state["mediaPlaybackStates"]
        assert "paused" in state["mediaPlaybackStates"]
        assert "none" in state["mediaPlaybackStates"]
      end
    )
  end

  defp assert_mobile_controls_fit(session, expected_width, expected_height) do
    PhoenixTest.Playwright.evaluate(
      session,
      """
      async () => {
        const deadline = performance.now() + 3000;
        let container = document.querySelector("#video-player-container");
        let hook = container && container.__videoPlayerHook;

        while ((!container || !hook) && performance.now() < deadline) {
          await new Promise((resolve) => setTimeout(resolve, 25));
          container = document.querySelector("#video-player-container");
          hook = container && container.__videoPlayerHook;
        }

        if (!container || !hook) {
          const lazyError = container?.dataset.lazyHookError || "none";
          const lazyDetail =
            window.__streamixLazyHookErrors?.VideoPlayer ||
            container?.dataset.lazyHookErrorDetail ||
            "none";
          throw new Error(`player hook unavailable; lazy error: ${lazyError}; detail: ${lazyDetail}`);
        }

        hook.nativeTouchControls = false;
        hook.playerUI.setNativeControlsMode(false);
        hook.playerUI.setIsPlayingFn(() => true);
        hook.playerUI.showControls();

        const bottomControls = document.getElementById("player-bottom-controls");
        const bottomRect = bottomControls.getBoundingClientRect();
        const ids = [
          "player-close-btn",
          "play-pause-btn",
          "mute-btn",
          "speed-btn",
          "tracks-btn",
          "settings-btn",
          "fullscreen-btn"
        ];

        const controls = Object.fromEntries(
          ids.map((id) => {
            const element = document.getElementById(id);
            if (!element) return [id, null];
            const rect = element.getBoundingClientRect();
            return [id, {
              left: rect.left,
              top: rect.top,
              right: rect.right,
              bottom: rect.bottom,
              width: rect.width,
              height: rect.height
            }];
          })
        );

        async function waitForOpacity(element, expected, timeoutMs) {
          const deadline = performance.now() + timeoutMs;
          let opacity = Number(getComputedStyle(element).opacity);

          while (Math.abs(opacity - expected) > 0.01 && performance.now() < deadline) {
            await new Promise((resolve) => setTimeout(resolve, 25));
            opacity = Number(getComputedStyle(element).opacity);
          }

          return opacity;
        }

        hook.playerUI.hideControls();
        const immediateControlsClass = document.getElementById("player-controls").className;
        const bottomOpacity = await waitForOpacity(bottomControls, 0, 2000);
        const controlsStyle = getComputedStyle(document.getElementById("player-controls"));
        const closeStyle = getComputedStyle(document.getElementById("player-close-btn"));
        const hiddenState = {
          controlsVisible: hook.playerUI.controlsVisible,
          isTouchDevice: hook.playerUI.isTouchDevice,
          sameControlsNode:
            hook.playerUI.elements.controls === document.getElementById("player-controls"),
          immediateControlsClass,
          controlsClass: document.getElementById("player-controls").className,
          controlsOpacity: Number(controlsStyle.opacity),
          coarsePointer: matchMedia("(pointer: coarse)").matches,
          hoverNone: matchMedia("(hover: none)").matches,
          closeOpacity: Number(closeStyle.opacity),
          closePointerEvents: closeStyle.pointerEvents,
          bottomOpacity
        };

        container.click();

        return {
          viewport: {width: innerWidth, height: innerHeight},
          controls,
          bottomBounds: {
            top: bottomRect.top,
            bottom: bottomRect.bottom
          },
          centerOverlayCount:
            container.querySelectorAll("#center-play, .play-overlay, .shortcut-feedback").length,
          seekButtonCount:
            container.querySelectorAll("#seek-backward-btn, #seek-forward-btn").length,
          pipButtonCount: container.querySelectorAll("#pip-btn").length,
          hiddenState,
          revealedAfterTap: hook.playerUI.controlsVisible
        };
      }
      """,
      [is_function: true, timeout: 5_000],
      fn state ->
        assert state["viewport"] == %{"width" => expected_width, "height" => expected_height}

        for {id, rect} <- state["controls"] do
          assert rect, "#{id} was not rendered"
          assert rect["width"] >= 44, "#{id} width is below 44px: #{rect["width"]}"
          assert rect["height"] >= 44, "#{id} height is below 44px: #{rect["height"]}"
          assert rect["left"] >= 0, "#{id} crosses the left viewport edge"
          assert rect["top"] >= 0, "#{id} crosses the top viewport edge"
          assert rect["right"] <= expected_width, "#{id} crosses the right viewport edge"
          assert rect["bottom"] <= expected_height, "#{id} crosses the bottom viewport edge"
        end

        for id <- ~w(play-pause-btn mute-btn speed-btn tracks-btn settings-btn fullscreen-btn) do
          rect = state["controls"][id]

          assert rect["top"] >= state["bottomBounds"]["top"],
                 "#{id} is not inside the bottom control bar"

          assert rect["bottom"] <= state["bottomBounds"]["bottom"],
                 "#{id} crosses the bottom control bar"
        end

        assert state["centerOverlayCount"] == 0
        assert state["seekButtonCount"] == 0
        assert state["pipButtonCount"] == 1
        assert state["hiddenState"]["controlsVisible"] == false
        assert state["hiddenState"]["closeOpacity"] > 0
        assert state["hiddenState"]["closePointerEvents"] == "auto"

        assert state["hiddenState"]["bottomOpacity"] <= 0.01,
               "bottom controls remained visible: #{inspect(state["hiddenState"])}"

        assert state["revealedAfterTap"] == true
      end
    )
  end

  defmodule MediaStub do
    @moduledoc false
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      conn
      |> put_resp_content_type("video/mp4")
      |> send_resp(200, "")
    end
  end
end
