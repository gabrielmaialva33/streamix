# Public iframe embed playback

## Scope and owner-approved StreamToken exception

BingeAPI and Viduki are optional, manually selectable playback sources for movies and episodes. The owner has
explicitly approved a narrow exception to the repository rule that browser playback URLs go through
`StreamixWeb.StreamToken`:

- an `:embed` provider may return a **public, credential-free third-party iframe URL** derived only from a validated
  TMDB or IMDb id;
- the exception covers only the two configured embed providers and only movie/episode iframe playback;
- it does not cover Xtream, Animezey, Embedplay, torrents, live channels, provider panels, HLS, redirects, CDN URLs, or
  any URL containing account credentials/userinfo;
- subscription/permission checks still run in `PlayerLive.mount` before the iframe is rendered. Billing sessions and
  watch history continue through the existing LiveView lifecycle.

There is no StreamToken on the iframe URL because the URL is not a capability to a Streamix or provider-private
resource. It is the public embed page itself, not a resolved upstream media URL. Server code never extracts or exposes
the media URLs behind that page.

**Source changes are manual only.** Embeds are not appended to `PlayerHelpers.failover_sources/3`. Media errors,
failed/slow probes and legacy `request_source_failover` events do not select another provider. BingeAPI does not fail
over automatically to Viduki, and Xtream/Animezey does not fail over automatically to an embed. Watch Party neither
offers embeds nor performs automatic source failover.

## Providers and URL shapes

`config/runtime.exs` defines the ordered provider templates. The migration/bootstrap creates catalog-less system rows
(`provider_type: :embed`, `is_system: true`, `visibility: :global`) with no username, password or sync worker.

| Provider | Movie | Episode (`series_id` is TMDB or IMDb) |
| --- | --- | --- |
| BingeAPI | `https://bingeapi.st/embed/movie/{id}` | `https://bingeapi.st/embed/tv/{id}/{season}/{episode}` |
| Viduki engine 1 | `https://www.viduki.net/1/movie/{id}` | `https://www.viduki.net/1/tv/{id}/{season}/{episode}` |

TMDB is preferred and IMDb is the fallback. Episode URLs use the **series** id, never the episode's own TMDB id.
Season/episode numbers and TMDB ids must be positive integers; IMDb ids must match `tt<digits>`.
`StreamixWeb.Catalog.EmbedUrls` rejects HTTP, userinfo, cross-origin templates and unexpanded placeholders.

Set `EMBED_ENABLED=false` to remove embed options without deleting provider rows. Tests do not inherit activation.
Changing a host requires updating the templates, CSP and JavaScript origin allowlist together.

## Manual selection

`PlayerHelpers.embed_sources/2` returns the enabled providers in BingeAPI → Viduki order only when the content has a
usable external id. Movie and episode detail pages append those entries to their existing source-pickers.

Selecting one opens `/watch/<type>/<id>?source=embed:<slug>`. The mount recomputes the enabled choices instead of
trusting the slug, rechecks authorization, and resolves the URL through the `:embed` clause of
`PlayerHelpers.resolve_stream_url/5`. Unknown/disabled references keep the original catalog source. Station mode does
not accept embed selection.

The API source endpoints do not list iframe sources because their signed stream endpoint cannot represent a third-party
HTML player. The public provider enum does include `embed` for provider metadata.

## Browser security and CSP

`StreamixWeb.Plugs.CSPNonce` restricts frames to:

```text
frame-src 'self' https://bingeapi.st https://www.viduki.net
```

No `sandbox` attribute is used: BingeAPI documents that sandboxing breaks its player. The iframe receives only
`allow="autoplay; fullscreen; picture-in-picture; encrypted-media"`. This means the third-party document runs its own
player code; the allowlist and absence of credentials are the security boundary, not sandboxing.

The `EmbedPlayer` hook accepts messages only when both conditions hold:

1. `event.origin` is exactly the configured BingeAPI/Viduki origin (also present in the static allowlist);
2. `event.source` is the mounted iframe's `contentWindow`.

No account credential, stream token, upstream URL or user identity is sent in `postMessage`. BingeAPI seek commands use
its exact origin. As with any third-party iframe, the provider sees the viewer's IP and the public TMDB/IMDb id being
requested; this is part of enabling the feature.

## Progress and failure behavior

- BingeAPI emits `time` and `duration` separately. The hook stores duration and emits `progress_update` only when both
  values are valid. Progress is throttled and emitted immediately after a backwards seek or on completion.
- Viduki `MEDIA_DATA` is matched to the current movie or to `show_progress.s<season>e<episode>` for the selected
  episode. Aggregate show progress and other titles are never written to the viewer's library.
- BingeAPI `error` and Viduki `viduki:all-servers-failed` show an error and tell the viewer to return to details and
  choose another source manually. They never emit `request_source_failover`.
- There is no byte-level QoE or StreamToken authorization inside the third-party document. The application-level access
  gate remains outside the iframe.

## Operational notes and rollback

Embed hosts can change or become unavailable. Keep the ordered templates, `frame-src` and the JavaScript allowlist in
sync, and exercise both movie and episode playback after changing them. Viduki's documented episode route
(`/1/tv/{id}/{season}/{episode}`) and postMessage contract were checked against its official documentation and a live
route response on 2026-12-22.

The provider-type migration expands the check constraint and seeds the two rows. Its down migration refuses to narrow
the constraint while embed rows exist rather than deleting provider data. Any removal of those rows is a separate,
deliberate operator decision.
