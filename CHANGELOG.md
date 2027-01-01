# Changelog

All notable changes to Streamix are documented here.

The format loosely follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- BingeAPI and Viduki are manually selectable iframe sources for movies and episodes with TMDB/IMDb ids, with validated
  postMessage progress and a CSP restricted to their public origins. Source changes are manual only: media/probe errors
  no longer trigger automatic provider failover, including in Watch Party. See `docs/embed-iframe-playback.md`.

- Animezey (`animezey.download`) is a first-class provider: its Turnstile session is injected by the operator,
  the pre-matched media catalog syncs sequentially with resumable Oban cursors and request budgets, and playback
  resolves short-lived download tickets on demand. Expired sessions mark the provider degraded until renewed.

- `ANIMEZEY_PROXY` routes Animezey through a residential/ISP egress proxy (HTTP CONNECT; no SOCKS5) on a dedicated
  Finch pool, so a datacenter VPS can reach the upstream, which rejects datacenter ASNs even with a valid session.
  Prefer IP-whitelist auth at the proxy; userinfo in the URL becomes `Proxy-Authorization`.

- `/stations` reads like a TV guide: a numbered channel list beside a featured station (its picture undimmed, the
  title or series and episode large, a bar between start and end times in Brasília time, what follows, "Assistir ao
  vivo"). On a wide screen picking a channel previews it in the feature; on a phone a row tunes straight in. Below,
  the providers' own 24h channels ("24H | Séries", "24HRS I SHOWS"...) are grouped into tabs (Séries, Desenhos,
  Filmes, Documentários, Shows, Fé) as a logo grid, adult categories left out and duplicates across providers shown
  once (`Catalog.list_round_the_clock_channels/2`).
- Station cards and the player's "A seguir" read cleanly: "Chaves · T4:E2 · A limpeza do pátio" instead of
  "Chaves (1973) · T4:E2 · Temporada 04 Episodio 02 (A limpeza do pátio)". `DisplayTitle.episode_name/2` drops the
  series title, a year, "S02 E14"/"S02E14", "Temporada X Episodio Y" and a generic "Episódio N", and the cleaning
  runs at display time, so stored programs need no rebuild.
- Series stations: random episodes around the clock, from one show ("Chaves 24h", "Os Simpsons 24h", "Friends 24h"
  and ten more) or a marathon of several ("Maratona de Sitcom", "Animação Adulta"). Series are named by TMDB id;
  the public copy with the most episodes plays, its episodes fetched from the provider when none are stored yet, and
  an episode without a runtime takes the series' median. `/stations` now groups Filmes and Séries, a card names the
  episode ("Chaves · T1:E4 · O Barril"), and in station mode the player never jumps to the series' own next episode.
- 24h stations at `/stations` ("Canais 24h" in the menu): eight channels built from discovery queries ("Terror Anos
  80", "Comédia Romântica", "Crime e Máfia"...), each a looping program of public, feature-length movies. Tuning in
  lands on the film on air at the current minute, the same for every viewer, with an "Ao vivo" badge and what comes
  next; the player follows the station to the next film on its own and never writes the viewer's progress or
  history. Each on-air station is a process that wakes when a film ends and announces the next one; the list shows
  live progress and how many are watching (a Presence count, never who). Programs rebuild daily at 06:30 UTC and
  fill empty stations at boot.
- The player takes a server-chosen start offset (`data-start-at`), which wins over the position saved in the browser.
- A Netflix-style player: chrome, pause screen, episodes panel, gestures and keyboard controls, a startup screen with
  the title's cover and plain-words loading stages, and "fill screen" as the default framing on desktop and phones.
- Playback telemetry records why a session ended (`end_reason`), why an engine was chosen (`engine_reason`) and which
  build the browser ran (`client_revision`).
- Provider-aware public catalog discovery through `GET /api/v1/catalog/providers`, including safe capabilities and
  synchronized counts without upstream URLs or credentials.
- `provider_id` and `provider_type` filters across public listings, categories, featured, home, curated shelves,
  ranked search, and suggestions.
- An executable OpenAPI 3 contract for all 25 catalog operations, served as JSON at `/api/v1/openapi.json` with an
  interactive UI at `/api/v1/docs`.
- `GET /api/v1/catalog/movies/:id/sources` and `GET /api/v1/catalog/episodes/:id/sources` list the equivalent playable
  copies of a title, best first, with provider health, raw title, container and the same version badges as the web
  source picker. Torrent copies and copies the stream endpoint would refuse are never listed.
- `GET /api/v1/catalog/series/:id/sources` offers the same per-provider series copies as the web series page, in the
  same order, with their playable season and episode counts.
- "Dramas curtos" at `/browse/reels`: the vertical short-drama series that providers tag with `[Reels] ...`
  categories, with those categories merged by name across every visible provider, category chips, infinite scroll and
  a catalog tab. TV clients get the same list from `GET /api/v1/catalog/reels` (`category`, `page`, `per_page`;
  series cards plus `reel_category`) and the merged categories with counts from
  `GET /api/v1/catalog/reels/categories`.
- "Jogos de hoje": providers with the operator-only `games_enabled` flag feed today's sports schedule (São Paulo time)
  into a rail on `/browse`, each match opening its live channel in the existing player. Finished matches leave the
  list. TV clients get the same matches from `GET /api/v1/catalog/games`.
- Canonical genres: a closed vocabulary of 24 pt-BR genres with stable slugs (`acao`, `ficcao-cientifica`, …) replaces
  the raw provider strings sync used to store ("sci-fi & fantasy", "comédia / drama", reels tropes). Provider genre
  strings and category names ("▶️ Terror & Suspense", "FILMES | Ação e Aventura") map onto it; anything else, such as
  streaming services, quality, language, release shelves, reels categories and adult categories, is never a genre.
  Movies get genres for the first time, from their categories. `Streamix.Catalog.canonicalize_genres/0` converts an
  existing catalog once (run it with the `sync` queue paused).
- Catalog, search and recommendation cards expose `genres: [{slug, name}]` next to the unchanged `genre` string.
- TMDB genres now own a title: the ids already present in TMDB detail responses, GIndex matches and YTS torrents are
  stored and applied to every copy of the same `tmdb_id`, and a nightly job (05:45) backfills the rest, once per
  `tmdb_id`, through a bare uncached request.
- "Todos os provedores" on `/browse/movies` and `/browse/series` finally has a filter: the canonical genres, with
  counts, as a sidebar on desktop and chips on mobile (`?genre=terror`). Provider categories still apply once a
  provider is selected.
- Response-contract tests covering success, validation, not-found, and authentication responses against the published
  schemas.
- Discovery recognizes people: when what the query leaves over names someone in the credits ("filmes do christopher
  nolan", "tom hanks anos 90"), each collection is narrowed to the titles they directed, wrote or star in, and their
  name joins the "Descobrir" chips.
- `/search` has a "Descobrir" row: a query that describes something ("terror anos 80 leve", "comédia romântica de
  natal", or any phrase of three words or more) shows what was understood as chips and the matching movies and
  series from the viewer's providers, loaded after the title results so those stay instant. Typing reuses a query's
  embedding for 30 minutes instead of spending the embedding API's shared per-minute budget again.
- Discovery search (`Streamix.AI.discover/3`): a query such as "terror dos anos 80 leve" is parsed, without a model
  call, into the genres it names, decades (released then, or set then) and tags. Genres, decades and the viewer's
  providers filter in Qdrant; tags and the genres a subgenre implies only add to the score, so titles still awaiting
  classification are ranked lower, never hidden. Qdrant collections now index their filterable payload fields.
  `Streamix.AI.DiscoveryEval` scores 30 reference queries by precision@10 against catalog facts.
- Fine-grained title tags from a closed vocabulary (`Streamix.Iptv.Tags.Vocabulary`): about 150 subgenres
  (slasher, possession, heist, space opera, isekai, dorama...), mood, pace, the era the story is set in, setting,
  audience, themes and source material. Gemini (`TAG_CLASSIFIER_MODEL`, default `gemini-3.5-flash-lite`) classifies
  each title once for all its provider copies, from its synopsis, TMDB keywords and credits, with the vocabulary as a
  response-schema enum; the catalog validates again and corrects an era of "today" on an older title. The hourly
  `ClassifyTitleTagsWorker` (own `tags` queue) works through pending titles and stops quietly when the daily quota is
  spent, so a free-tier key finishes over several days. Tags are written into the embedding text and carried as
  Qdrant payload slugs.
- Every title now keeps its TMDB keywords ("time travel", "heist", "based on novel or book") and the credits people
  search by: billed cast, directors and writers (a series' creators count as writers). Movies had no credits at all:
  TMDB sent them with every detail request and they were dropped. The nightly 05:45 job became
  `BackfillTmdbMetadataWorker`, which fetches genres, keywords and credits in one uncached request per `tmdb_id`,
  four at a time; a job's `"limit"` arg lifts its nightly cap for a one-off catch-up.

### Removed

- The avbridge and h265web player engines, with their `FEATURE_AVBRIDGE` and `FEATURE_H265WEB` switches and 23 MB of
  vendored files. Both were off in production and no recorded session used them. On the 4K HEVC files they targeted,
  AVPlayer starts and seeks about three times faster than avbridge, and h265web did not start at all.
- The "Dramas curtos" tab is gone from the catalog menu. `/browse/reels` still opens by URL and the TV API
  (`/api/v1/catalog/reels`) is unchanged.
- Retired the classic GIndex transport, `workers.dev` endpoint pool and folder-scan workers. The production provider
  migrates in place to `:animezey`; legacy `/gindex/*` routes and `gindex_*` database columns remain only as
  compatibility names for the existing catalog and viewer history.

### Changed

- The Animezey sync reads a title's files only when its listing entry changed, so a run over an unchanged catalog costs
  about 180 requests instead of about 18,000. It runs every 6 hours, newest titles first, and every title is still read
  again within 60 days.
- Migrations are consolidated: every table is created in its final shape, without the later `ALTER TABLE` and
  data-repair steps. The resulting schema is the same except for the unused `gindex_scan_roots` table, which is gone.
  Kept migrations retain their versions, so a database already at the previous head has nothing to run. A database
  behind that head must be recreated (`mix ecto.reset`), because the folded steps no longer exist.
- A degraded provider's catalog stays browsable: its titles remain in listings, search, shelves and the provider
  directory instead of vanishing, and playing one fails with an explicit `:provider_degraded` error. Its copies are
  not offered as alternative sources. Only the operator switch (`is_active`) hides a catalog.

- The compose files move to TimescaleDB 2.32.3-pg17, Redis 8.12.2 and Qdrant v1.20.3. Running services keep their current
  image until each one is recreated by hand.

- The release turns off BEAM scheduler busy-waiting (`+sbwt none +sbwtdcpu none +sbwtdio none`, overridable via
  `ELIXIR_ERL_OPTIONS`): on the shared VPS an idle node spent ~10% of a core spinning.
- The postgres image moves to TimescaleDB 2.32.1-pg17 and rabbitmq to 4.4.1-management-alpine in both compose files.
  Production only picks them up when an operator recreates those services by hand; the TimescaleDB recreate needs
  `ALTER EXTENSION timescaledb UPDATE;` before restarting the app.
- The qdrant image moves to v1.20.2 and the postgres image to TimescaleDB 2.32.0-pg17 in both compose files.
  Production only picks them up when an operator recreates the `qdrant`/`postgres` services by hand; a TimescaleDB
  recreate needs `ALTER EXTENSION timescaledb UPDATE;` before restarting the app.
- The Drive (GIndex) movie catalog shows each film once: copies sharing a TMDB id (1080p, 4K, dubbed, a second
  folder) collapse to one card, the copy with a poster and a TMDB title first, and the film's page lists the others
  under "Outras versões" with their version badges. Drive movies and series are filtered by genre from the same
  sidebar as the IPTV catalog (`Catalog.list_gindex_genres/1`), open newest first with undated titles last, and the
  movie tab counts titles instead of files.
- Watch history groups each series into one card with its latest watched episode, episode count and watch time,
  and each film into one card, across providers (TMDB id, else the catalog's normalized title). Episode filters still
  count individual episodes; removing a card clears all of that title's history for that user.
- Saved movies open their page from "Minha lista" (the home shelf and `/favorites`), like every other title card,
  instead of starting playback; channels and episodes still play straight away.
- Channel lists (catalog, guide, home) put the providers' placeholder and one-off event channels ("(01)", "[F1]
  Piloto", "21:30 • Hawks x Lakers") after the named channels, so they open on real channels.
- "Em Alta Agora" shows each film once instead of once per provider copy, and drops its "7 dias" period menu: the
  shelf ranks catalog signals, never viewing activity, so the period changed nothing.
- The TV guide (`/guide`) lists every channel with programming in the window, not the first 100 by name: favorites
  first, then channels with a real schedule (not one all-day placeholder program), 30 at a time with more loading as
  the list scrolls ("Mostrar mais canais"). Channels without a guide are left out (`airing_between:` on
  `Catalog.list_visible_live_channels/2`), the same channel from two providers or in FHD/HD/SD is listed once, and a
  day-long entry some guides lay over the real schedule is dropped, so one program is on air at a time. On a wide screen
  it is one table under a sticky half-hour ruler, programs at their real start and length, past ones dimmed, the one
  on air marked "No ar" with its progress, and a single "now" line across every row; on a phone each channel shows
  its programs from now on. The window opens on the half hour and is named by day ("Hoje, 13:30–16:30").
- The 24h channel tabs on `/stations` show 24 channels and load the rest as the grid scrolls ("Mostrar mais").
- Semantic search embeds each title as labelled lines (genres, TMDB keywords, directors, writers, billed cast,
  tagline, synopsis) through one text builder shared by both embedding providers, instead of title, genres and plot.
  Results and "similar titles" list each title once instead of once per provider copy, and "similar to X" no longer
  answers with X's other copies. Points carry their `variant_key`; the next nightly index run re-embeds everything.
- Title pages warm the copy their play button opens: the movie page warmed the requested movie even when the source
  ranking picked another provider's copy, and now re-warms when the viewer switches source; the episode page warms the
  first block too (it lacked the provider, so only the redirect was warmed); the series page warms the episode
  "Assistir"/"Continuar" will open.
- Fewer titles start on the slow WASM engine: the browser capability check asks about file playback for progressive
  MP4/MKV (it asked about Media Source Extensions, which made iPhones reject files Safari plays natively), and only
  "not supported" rules the native player out; "not smooth" now just lowers the resolution.
- A title page warms the engine its "Assistir" button will use as soon as the page is idle, so phones, which never
  hover, no longer pay the whole AVPlayer runtime load on the first tap.
- A production deploy recreates only the app container. It used to start and recreate dependencies whose image
  changed, so merging an infrastructure image bump restarted the shared Postgres and Redis.
- Production app logs go to journald (`journalctl -t streamix`), so they survive the container being recreated on
  every deploy.
- A title whose provider has to probe its sources opens at once on a startup screen and plays when a source is named;
  a probe that fails, or one slower than its budget while another provider has the title, moves to that provider
  server-side, so the first try plays.
- VOD blocks stream to the viewer while they download, a dropped upstream connection resumes from the first missing
  byte, readahead grows for providers slow to answer, and providers are ranked by how their VOD actually plays.
- Live HLS reuses its synthetic master playlist and prefetches the first live segment.
- Confirmed missing VOD files are hidden for seven days, and buffering metrics count rebuffering only.
- API framework JSON errors under `/api` now use the existing v1 `error.code` / `error.message`
  envelope instead of `errors.detail`. Endpoint-specific errors and success payloads stay compatible.
- Stripe webhook rejections return a constant public message; internal reasons are logged with redaction.

- **Breaking:** catalog success responses now use a consistent `data` envelope and put pagination, applied filters,
  totals, and section metadata under `meta`. Error responses retain the stable `error.code` / `error.message` shape.
- Catalog path and query parameters are now cast and validated from the executable schema before controller code runs;
  malformed values return `400`, while missing well-formed resource identifiers return `404`.
- Public movie and series listings now aggregate active global/public providers, collapse canonical duplicates, and
  include a safe `provider` reference on every serialized catalog resource.
- Ranked movie and series search now applies the same canonicalization after relevance scoring.
- Episodes embedded in `GET /api/v1/catalog/series/:id` now carry `season_number`, like the episode detail.
- The home genre filters use canonical slugs and exact matches; before, only "Drama" matched, because the filter
  values were English and compared as substrings of pt-BR genre names.
- A failed provider health probe no longer marks the provider unavailable on its own: the control-plane rule decides
  (degraded at first, unavailable after three failures in a row or a terminal reason), so a probe that times out
  while the app boots after a deploy shows "instável" at most, not the red "Provedor IPTV indisponível" banner.
- EPG sync no longer requests `/xmltv.php` from a provider whose channels declare no EPG id; there is nothing a guide
  could attach to, and panels like that answer 404.
- The web app shows clean titles: provider release noise (`[LEG]`, `[L]`, `4K [Hybrid]`, `(2025) (2025)`, `[Reel]`,
  dotted file names, "Série - S01E01 - " prefixes, channel list numbers) stays in the stored name and leaves the cards,
  hero, detail pages and player title.
- The movie page picks its source with the same picker as the series and episode pages (`?source=<id>`), instead of
  cards showing "Stream <id>" and a category link.
- "Para você" and "Títulos similares" show one card per title, and similar titles no longer include the page's own
  title through another provider's copy.
- "Continuar assistindo" leads an episode with its series and position ("T1 E2") and falls back to the series cover,
  and resumes each title once: the latest copy of a movie (same TMDB id or clean title) and the latest episode of a
  series stand for the others.
- Source badges read `LEG`/`DUB` from the shelf a copy sits on ("▶️ Legendados", "FILMES | Legendados") when its name
  says nothing, and copies of one provider with the same badges are offered once by the web pickers and
  `GET /api/v1/catalog/{movies,episodes}/:id/sources`; playback failover still tries every copy.
- "Lançamentos" stops at the current year, and GIndex reads the last plausible year in a release name, so
  "Blade.Runner.2049.2017" is from 2017.
- One set of web controls: `<.button>` and `<.badge>` variants, pill filter chips with pt-BR counts ("76,1 mil"),
  styled selects, shared page and section headers, one page gutter, an opaque header once scrolled, and one relative
  time ("agora", "há 5 min", "ontem"). On title pages "Assistir" is the only primary action.
- The phone shell's last tab is "Mais" (Guia, Torrents, Assistir juntos, Histórico, provedores, configurações), so it
  reaches what the desktop header offers.
- Search "Todos" previews each type (two rows on phones, one on desktop) with "Ver os N filmes"; the full list and
  "Mostrar mais" live in each type's filter.
- Catalog toolbars put the type tabs on a line of their own (the active tab is never cut), name the catalog
  ("Catálogo: IPTV / Google Drive") and the sources ("Fontes: todas"), and no catalog page or search scrolls
  sideways on a phone. Phone grids have two poster columns (three from 540 px) with 14 px titles and a favorite
  button that no longer covers the poster.
- "AO VIVO" is shown only when a programme is on now; other channels say "TV" and "Programação indisponível"
  without a guide. Missing posters show the clean title, and missing team crests a neutral monogram.
- Series episodes show a 16:9 still (or the series art), a progress bar or "Concluído", and titles such as
  "Piloto · T1 E1".
- Plans show prices as "R$ 9,99", statuses in Portuguese and "Assinar plano"; Settings shows the account e-mail
  read-only instead of a change form that did nothing; the Watch Party hub no longer hides under the phone nav.
- 404 and 500 pages render inside the app's layout (styles, a "Página não encontrada" / "Algo deu errado" title, dark
  theme) with a button back home, instead of a bare white page with a missing illustration.
- Prices keep their currency with pt-BR numbers everywhere (public plans, admin plans and billing): "R$ 1.234,56",
  "US$ 10,00", "€ 10,00", where the admin briefly showed every currency as reais.
- The public landing page uses clean titles, the app's 0–5 rating scale and "TV" instead of a fixed "AO VIVO", and
  its cards lead to the title (through login).
- Google Drive title pages share the IPTV title pages' hero, badges, back link and actions, with clean titles and
  nothing under the phone navigation.
- Accessibility: carousel arrows are named and visible on keyboard focus, the gallery preview is a real dialog,
  functional text meets WCAG AA contrast, the phone logo link has a name, login and sign-up have a main landmark,
  and the provider form returns focus to its trigger. axe violations on the audited pages went from 10–23 per page
  to 0–1.
- Meus provedores no longer lists the platform's system providers to regular users (admins still manage them, without
  a delete button); a provider's catalog has a header with its name, a way back and a 44 px "Sincronizar". Torrents,
  Dramas curtos (now with search) and the admin pages (pt-BR intervals, "R$ 0,00", accents) got the same polish.
- The player handles its edges: when the browser blocks autoplay it shows a large play button instead of an endless
  spinner; errors offer "Tentar novamente" (now clickable) and "Voltar"; a resume toast offers "Recomeçar"; the end
  of a movie or last episode offers "Assistir novamente" or "Voltar"; the timeline is a keyboard slider ("Posição do
  vídeo", arrows, Page Up/Down, Home/End); and the update notice moves to the top while a player is open.
- Watch Party rooms on phones keep the header clear and the video visible under a shorter chat sheet; a full room
  disables "Entrar"; copying the invite says "Copiado!"; the paywall returns you to the room or title afterwards.
- The player shows a centered spinner while buffering instead of a red pulsing dot (which read as recording), has
  an "Áudio e legendas" button in the control bar with a quick subtitles on/off (also on the `C` key, restoring
  the last subtitle used), and every control is a 44 px target with a backdrop on phones.
- The Guia on desktop has a readable channel column and a timeline: programme blocks are as wide as their share of
  the visible window, with a "now" marker and the current programme highlighted.
- Minha lista, Histórico, Guia, Planos, Configurações, Watch Party, Torrents and Meus provedores share one page
  header; empty lists share one empty state with an "Explorar catálogo" way out. On phones, a title page puts
  Watch Party, Lista, Trailer and TMDB in one labeled row under "Assistir". Histórico names episodes
  "Série · T1 E1" with the episode title below, and Minha lista moves the type off the poster.
- Minha lista uses the poster grid with touch-visible actions, Histórico no longer stacks its type badge on the
  progress bar, and the Guia has compact phone rows and category chips without the "Canais |" prefix.

### Security

- Phoenix, LiveView, Mint, Postgrex, Decimal, HPAX and YamlElixir move to the releases that fix the advisories published
  in December 2026.

- OpenSubtitles and SubDL downloads validate and pin every redirect destination and cap compressed/downloaded bodies at 32 MiB.

- Image resizing and HLS upstream fetches pin authorized IPv4 addresses through bounded HTTP/1 pools, preserving Host/TLS identity and body limits. IPv6-only upstreams fail explicitly; each redirect is authorized separately.

- Client IP and rate-limit buckets now trust only an explicitly configured `TRUSTED_PROXY_CIDRS` chain, parse from the nearest hop and normalize IPv6, including IPv4 peers seen as `::ffff:a.b.c.d` by the `::` listener. The production compose trusts loopback and the `shared_network` gateway (the cloudflared hop), overridable from `.env`; elsewhere the default uses only the socket peer.

- Live upstream recovery logs now use opaque content references instead of provider/content keys.

- Dependency updates fix three more advisories: `phoenix` 1.8.17 (EEF-CVE-2026-129344, EEF-CVE-2026-128361) and
  `db_connection` 2.10.3 (EEF-CVE-2026-133555).
- Dependency updates fix three advisories: `phoenix_live_view` 1.2.14 (EEF-CVE-2026-126334), `plug` 1.20.4
  (EEF-CVE-2026-120287) and `idna` 8.0.0 (EEF-CVE-2026-117678), with `swoosh` 1.30.0 allowing the new idna.
- `mint` 1.12.2 fixes EEF-CVE-2026-155482: a hostile upstream could burn CPU with an oversized `content-length` header.
- Watch history, playback progress and favorites are sealed per user: AES-256-GCM rows under a random library key
  that only the user's password (PBKDF2, 600k iterations) or a secret held by their own session can open. Neither the
  database, its backups, Redis, Qdrant, the logs nor the admin panel can tell which content anyone watched. The threat
  model and its limits are in [`docs/privacy.md`](docs/privacy.md).
- Personalization (taste profile, insights, recommendations, personalized shelves) is computed inside the user's
  session and cached in node memory only. The Qdrant `user_profiles` collection and `UpdateUserProfileWorker` are
  gone.
- "Em alta" ranks recent, well-rated titles instead of counting views, which on a small instance would tell who
  watched what.
- Logs never pair a user with content, nor name content: request lines show route patterns (`GET /watch/:type/:id`)
  without `user_id`, streaming logs tag content with a per-boot opaque reference, upstream URLs lose their stream
  ids, and the sample nginx log format drops query strings, `Referer` and client addresses. Stream tokens are
  encrypted instead of signed.
- `playback_sessions` stops recording what a screen plays and deletes slots when playback ends, QoE samples no longer
  store a user, `watch_events` is emptied, ended Watch Party rooms are purged after a day instead of 90, and
  personal-provider VOD bypasses the on-disk block cache.
- The migration is an expand step (new `sealed_watch_progress`/`sealed_favorites` tables, nothing dropped, renamed or
  made stricter), so the previous image survives the deploy window and an image rollback. A later release retires
  the plaintext tables and the cleared columns.
- Upgrading ends every session once: web users and TV/mobile apps log in again, and the API bearer token now carries
  the session's library secret (88 characters). Each user's plaintext history is sealed at their next login; run
  `Streamix.Library.purge_legacy_plaintext/0` to delete what is left.

### Fixed

- Series and movies stop showing another title's cast, tagline and episode names. Ids reused by a supplier had left
  thousands of rows with the TMDB match of a different show (Yellowstone listed the episodes of Severance). A TMDB id
  the panel gives, in the series info or in its episode titles, now replaces a wrong match and drops what came with it.
- TMDB is asked for the clean title and its year instead of the listed name ("FBI [L] 2018", "Duna 4K - 2021"), which
  matched almost nothing. The release date a panel sends, or the year in the name, now fills the release year, a panel
  rating of 0 no longer erases the TMDB one, and the nightly picture backfill reaches titles it never got to.
- Titles read "Yellowstone" and "River" instead of "Yellowstone 2018" and "River - 2021", and the player names the
  episode instead of showing "TMDB ID: 73586". The browser tab and the player bar follow the same rule.
- Episodes no longer all last "21min": a panel that reports one constant duration for a whole series is ignored and the
  TMDB runtime is shown.
- The red "Provedor IPTV indisponível" banner only appears when an IPTV provider is down, not when another source is.
- The sample nginx proxy starts even when one of its image hosts no longer resolves; a dead domain used to keep every
  proxied poster offline after a reboot.
- Favorites and watch history survive a supplier renumbering its library, or an account moving to another panel of the
  same supplier. The provider sync now matches stored movies and series to the new list by title before writing, so a
  title keeps its entry under its new id, duplicates redirect to the one that stays, and a series no longer turns into
  another show that inherited its id. Stored episodes of renumbered series are fetched again.
- Movie syncs finish again after a large reimport. Titles the supplier dropped were deleted in one statement that hit
  the query timeout on every run, so stale copies piled up and the movie count stopped updating; they are now removed
  in batches.
- Movies no longer stop with a network error when every provider connection is busy. The next block now waits up to 10 s
  for a connection (or for the provider to stop answering 429) instead of cutting the response, and the player reconnects
  up to three times where the movie dropped before it shows an error.
- An Animezey title whose file id changed plays again: the title is read once more on play and the whole series is
  updated with it. A file that is really gone leaves the catalog, and the player says the file is unavailable instead
  of blaming its format.
- An expired Animezey session, an upstream outage or one unreadable title no longer makes the catalog sync lose its
  place and start over: it resumes from the saved position.
- Titles Animezey stopped listing stay hidden instead of returning to the catalog, unplayable, after a week. If a
  category comes back less than half its size, nothing is hidden.
- Animezey episodes without a number upstream are numbered from their file name instead of being dropped, and series
  listed among the movies are stored as series.
- `priv/repo/seeds.exs` creates the default IPTV provider again: it still called the retired `Streamix.Iptv` facade and
  crashed when the `IPTV_*` variables were set.
- Animezey titles play from a server behind `ANIMEZEY_PROXY`. A download ticket only works from the IP that requested
  it, and the video was fetched directly, so every title answered 403 and showed the "subscription expired" clip. The
  media and the audio/subtitle track probe now leave through the same proxy as the API, on their own connection pool,
  so the proxy plan has to allow the video traffic.
- An Animezey title no longer freezes seconds after it starts. `ACCOUNT_CONNECTION_LIMIT` exists for Xtream accounts
  that allow a couple of connections, but it also counted the blocks an Animezey player reads ahead, so the next block
  was refused. Animezey has no such account and now answers only to `VOD_CONNECTION_CEILING`.
- Animezey titles start on the right player engine. The page stopped telling the player what kind of file it was, so it
  tried HLS on an MKV or MP4 and failed three times before moving on, several seconds later.
- Pressing play on an Animezey title no longer loses to the catalog sync. Both share one request per second, and a
  waiting player now takes the next slot; the total request rate is unchanged.

- Animezey sync continuations no longer disappear when a slice finishes within the worker's 30-second uniqueness window:
  the scheduled continuation does not collide with the executing slice it replaces. Media ingestion selects video files
  only, keeping subtitles and artwork out of playback sources.

- MP4 movies and episodes start in the browser's own player again. The codec question listed video and audio together,
  which Chrome answers with "not supported", so ordinary H.264 + AAC files went to the slower WASM engine; what each
  browser had learned from that is discarded once. A file that opens without a picture (HEVC or MPEG-4 in Chrome)
  moves to the WASM engine at the saved position instead of playing sound over black.

- A movie whose upstream connection drops mid-transfer continues at the right byte. The proxy counted from the start of
  the file, not from the range the player had asked for, and could splice in another part of it; it now keeps the
  original range, and stops when the upstream answers with a different offset or file size.

- Playlist and image fetches share up to 32 connections per address, so a provider's full fetch allowance no longer queues
  behind 4, and a failed IPv6 lookup no longer refuses a host whose IPv4 address is authorized.

- Aggregate movie/series browsing can use complete-set canonical snapshots (`CANONICAL_VISIBLE_SNAPSHOTS=true`,
  opt-in outside tests): late variants no longer replace earlier page representatives, and grouping is deterministic
  within the visible filtered catalog. Snapshot IDs are bounded in memory and every page rechecks visibility.

- Torrent session lookup ignores terminated owners while the Registry asynchronously removes their keys.

- Active Stripe subscriptions grant paid access only with a confirmed current invoice; explicit trials remain supported. Current mapped item prices win over stale checkout metadata, historical customer events cannot replace the portal customer, and invoice records require stable Stripe identity without losing richer invoice details.

- Cold image bursts wait in a bounded queue while only two resizes execute; producer lifetime is tied to the cache manager so restarts cannot accumulate workers.

- Offline consent stays visible across open tabs. A tab with an expired storage session offers an explicit reload instead of silently ignoring a new opt-in.

- Explicit station offset zero overrides saved playback just like positive offsets; ordinary playback retains local resume when no offset is supplied.

- Torrent sessions also expire when their initial caller disappears before the first viewer joins.

- Stripe webhooks persist transactional receipts and refresh current subscription state before applying financial events, so delayed deliveries cannot resurrect canceled plans. Reconciliation reports partial failures and retries through Oban with aggregate-only logs. Manual grants remain independent.

- Pending Stripe checkouts record payment state without activating access. Asynchronous outcomes are handled, paid records resist late pending/failure updates, and provider transitions preserve administrator-granted plans. Trials activate through explicit subscription state.

- Docker browser runners now reject remote endpoints before any asset installation/build or port allocation, with explicit guidance for local contexts.

- Image resizing coalesces simultaneous requests, admits at most two producers, publishes complete files atomically, and evicts expired images within a 512 MiB / 10,000-entry disk budget. Saturated requests receive a retryable 503.

- Offline favorites/history now require explicit browser opt-in, use an opaque account namespace, and are removed on logout or account switch; late writes and stale tabs cannot repopulate them.

- Player resume positions and track choices now use account and media-type namespaces; ambiguous legacy positions are discarded while device volume is preserved.

- The episode dialog now moves and contains keyboard focus, makes background controls inert, and restores focus on close or player teardown.

- Catalog API posters now share the web image normalization and private-target filtering while retaining their own cache version.

- Personalized movie and series shelves apply the selected genre before limiting candidates, so eligible titles beyond the initial window remain discoverable.

- Series detail sync now counts task timeouts as failures and retries the same batch within a five-attempt budget, avoiding lost or endlessly recreated retry jobs.

- GIndex requests that exhaust their pacing deadline now return retry guidance without bypassing the upstream rate cap.

- Restored the Phoenix and deployment guides linked from onboarding, with an offline link check in the test suite.

- Idle torrent sessions now stay stopped after the last viewer leaves instead of restarting downloads.

- Semantic search and "similar titles" work again: NVIDIA retired `nvidia/nemotron-3-embed-1b` on 2026-11-23 (410
  Gone), which stopped the nightly embedding index. The default model is now `nvidia/nemotron-3.5-embed-1b` (same
  2048-dimension vectors); the next `IndexEmbeddingsWorker` run re-embeds every title. The new model screens its
  input and refuses a whole request when one text trips the filter; such a title is now isolated and left out of the
  index instead of discarding the run. A 5xx from NVIDIA (the endpoint answers some requests with "service inference
  failed") is retried with backoff, four times while indexing and once for a search query.
- Semantic search no longer answers with titles that left the index. Indexing only ever added and updated Qdrant
  points, so titles removed from the catalog, from an inactive provider or (for anime) reclassified kept matching
  with vectors from a retired model; a whole-catalog run now deletes those points after each collection.
- Semantic similarity floors are re-measured for `nemotron-3.5-embed-1b`: text queries 0.40 (was 0.25), similar
  titles 0.50 (was 0.40), profile recommendations 0.45 (was 0.35). Off-topic searches such as "receita de bolo"
  no longer return titles that only share a word.
- Xtream providers fail over across all registered domains for sync, health, metadata, EPG and playback, and
  prefer the fastest live domain; a dead domain no longer stalls requests for ~23 s or caps live viewing at one
  stream.
- Audio no longer crackles or hisses on Bluetooth headphones and phones in the software (AVPlayer) player: the
  AudioWorklet buffer is sized above a Bluetooth sink's render burst (mobile 48, desktop 24), since without
  SharedArrayBuffer every audio chunk is a main-thread round trip.
- Drive movies and series showed their file name ("007 (1969) - 007 A Serviço Secreto... [1969] 1080p Dual Áudio
  5.1") although TMDB had matched them: TMDB details were only read when a synopsis, cast or images were missing,
  and the matcher had already stored a synopsis. A missing title or year now counts too, so enrichment fills them.
- Home poster shelves keep cards equally tall when a movie or series has no release year, including “Para você”,
  by reserving the metadata line without changing card widths.
- A series saved to "Minha lista" opened the movie player with the series' id from the home shelf.
- The movie and series catalogs opened on titles without a year (unmatched, most without a poster, such as "1 -
  Harry Potter E A Pedra Filosofal"): newest-first sorting put NULL years first. They now come last.
- The TV guide and the EPG "now/next" lines showed times in UTC (three hours ahead): the release has no time zone
  database, so `DateTime.shift_zone!/2` failed and the fallback printed UTC. Times are now Brasília's fixed UTC-3
  (`StreamixWeb.Content.LocalTime`), shared with the stations' clock.
- A GIndex scan slice could run past Oban's two-hour timeout and be killed mid-run: Worker folders that answer 500 on
  every attempt cost about ten minutes of capped retries each, so a 1,500-request slice never reached its budget.
  Slices now also yield after 90 minutes and resume from their saved progress.

- The "Descobrir" row stayed empty in production: discovery ranked the torrent catalog's copies first and the web
  list, which shows Xtream titles only, then dropped them all. It now searches only the providers the web lists.

- Include lazy decoder preparation in the AVPlayer startup budget and preserve remaining recovery time across pauses and watch-party holds.

- Remove native playing and metadata listeners on activation replacement, session changes and player teardown.

- Audio diagnostics no longer reroute or silence native playback; cancelled and timed-out probes release their listeners, captures and audio contexts.

- Reevaluate learned AVPlayer choices after three days, stop learning slow startups, and clear AVPlayer evidence after stable native playback.

- Give AVPlayer bootstrap its own bounded startup budget and try native MP4 once on a first-frame timeout, discarding failed engine memory.

- A terminal playback error is recorded as an error, not as a cancelled or restarted session.
- Playback sessions report the device class (mobile/desktop); it was always `unknown`.
- A playback session that ends because the viewer closed the tab, reloaded or navigated away is still recorded: the
  player sends its summary with `sendBeacon` to `POST /api/qoe/beacon` (session cookie, CSRF token in the body), since
  the LiveView socket is already gone at that point.
- The VOD block cache survives a deploy: on boot it reindexes the blocks already on disk and trims them to
  `VOD_CACHE_MAX_BYTES`. Before, each restart left the previous blocks unreachable and uncounted, so the cache never
  served a block across a deploy and grew past its budget without limit.
- The admin users page lists every user ("Carregar mais"), not only the first twenty.
- Favorites and history keep their type filter in the URL, so back, reload and shared links keep it.
- The PWA install prompt recognizes an iPhone home-screen app as installed (`navigator.standalone`).
- Player toasts and overlays cancel their timers when replaced or when the player closes.
- Prices on the plans and billing pages are formatted in the plan's currency instead of always "R$".
- The first tap on a phone shows the player controls at once.
- A movie or episode whose native playback fails before its first frame (an aborted or unexplained media error, or a
  rejected `play()`) now tries the AVPlayer engine once instead of ending on an error screen; before, only decode and
  unsupported-format errors did. Playback telemetry records the failure as `error_code` (`media_decode`,
  `media_unsupported`, `media_aborted`, `media_network`, `media_unknown`, `play_rejected`).
- `POST /api/v1/auth/register` with an email already in use answers `422` with `email: has already been taken`;
  it crashed into a `500` because a validation option was not text.
- Rate-limit buckets are separate per route group. They all shared one counter per client, so a viewer's HLS
  segments spent the allowance of the stream proxy, the login and the QoE beacon; and the stream proxy, which
  answers every range request of a household's devices, now allows 600 requests a minute instead of 60.
- The Prometheus reporter no longer grows without bound when nothing scrapes `/metrics`: raw distribution samples
  are folded into their buckets every minute (production held 17.8 million samples, 3.3 GB, after five days).
- A live channel that answered 404 stays marked through provider syncs for its 24-hour recheck window, and the
  player says it is off the air instead of retrying it. Every sync used to clear the mark, since panels keep
  listing channels whose stream is gone, and viewers looped on such a channel.
- The nightly embeddings run reads the catalog in pages instead of one query that held a database connection past
  its 15-second limit.
- Every active Xtream provider's TV guide is refreshed hourly when due. Before, a guide only refreshed when someone
  opened the channel page filtered to that provider, so a non-global provider's guide ran out and its channels showed
  no programs.
- The "play" button shown when the browser blocks autoplay, and the replay button at the end of a title, start the
  video again; both threw `this.play is not a function` after a player refactor.

### Security

- `return_to` links are followed only when they point to a path on this site. Five pages accepted `/\host`, which
  browsers treat as `//host`, so a crafted link could send a viewer to another site.
- Logged failure reasons go through `Streamix.SafeLog`, so upstream URLs and credentials inside a reason no longer
  reach the logs as written.

## [v0.0.1] - 2026-04-13

Initial pre-release. Everything built so far is bundled into a single baseline tag.

### Added

- Phoenix 1.8 + LiveView 1.1 application scaffold with password-based auth and role-based access.
- IPTV context: Xtream Codes providers, catalog sync, channel/movie/series browsing, favorites, history, and watch
  progress.
- GIndex provider support with movies, series, anime, scraper, parser, URL cache, and workers.
- EPG database schema, sync, caching, and LiveView channel-card integration.
- AI embedding support via Gemini / NVIDIA plus Qdrant-backed semantic search and recommendations.
- RabbitMQ + Broadway as an optional distributed queue path alongside Oban.
- Billing plans, subscriptions, premium access checks, and a public plans page.
- Admin dashboard with plan CRUD, user management, and subscription management.
- Watch Party with rooms, participants, chat, presence, drift correction, and dedicated LiveViews.
- AI-powered home sections, personalized recommendations, genre filters, and viewing insights.
- TimescaleDB hypertables and continuous aggregates for event-heavy datasets.
- Signed stream URLs for all content types plus a live multiplexer path.
- Hybrid video player with HLS support, track selection, diagnostics, and buffering controls.
- Circuit breaker protection for IPTV providers.
- Service worker, manifest, installable PWA support, offline metadata sync, and update notifications.
- Client-side dark/light mode toggle and theme persistence.
- Mobile-first REST API (`/api/v1`) for auth, favorites, history, providers, telemetry, EPG, catalog, search, and
  recommendations.
- Rate limiting, CORS handling, secure stream tokens, and CSP nonces.
- Branded login/register pages, custom error pages, and a landing page with hero trailer and carousel.
- Redis + ConCache layered caching and Finch connection pooling.
- Comprehensive Oban workers for provider sync, EPG, GIndex, embeddings, and user profile updates.
- Cloudflare-oriented image proxy support.
- `mix precommit` and `mix quality` developer workflows.

[v0.0.1]: https://github.com/gabrielmaialva33/streamix/releases/tag/v0.0.1
