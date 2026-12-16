# Canonical visible catalog pagination

`CANONICAL_VISIBLE_SNAPSHOTS=true` enables complete-set canonical pagination for
`Catalog.list_visible_movies/2` and `Catalog.list_visible_series/2` with dedupe enabled.
It defaults to **false outside tests**, true in tests. No migration or backfill is required.
Provider-specific and public catalog listings/counts retain their existing SQL behavior.

Each call reads identity and sort metadata from the existing visibility/filter query,
ordered by ID. A SHA-256 signature covers the entire returned set. The node-local cache
key includes the caller, entity and sort; its value is only an ordered tuple of canonical
IDs. It retains at most 32 entries / 32 MiB of ID terms, expiring after 30 seconds.
Oversized tuples are served without caching. Cold builds run in the request process.
Hydration uses the same authorized query, and only the page receives genre preloads.
There is no cached permission verdict or cross-user canonical representative.

Grouping first joins all rows with the same explicit TMDB ID, including localized names.
Title/year groups without an ID join only an unambiguous compatible identity; undated
copies attach last. Unknown metadata cannot connect two distinct IDs or two known years.
An undated TMDB anchor with conflicting proposed years stays separate from those groups.
Placeholder titles remain separate without a shared TMDB ID. Ambiguous copies keep their
own group rather than being assigned according to arrival order. The representative
score and card ordering remain those of the previous visible catalog path.

For an unchanged visible/filter set, all pages use the same full partition: a richer
variant beyond the old prefix can no longer replace a card after the earlier page was
served. As with any offset API without a snapshot cursor, concurrent catalog changes
between calls can move positions. Hydration refuses revoked items even if access changes
between signature and page queries; that concurrent page may be short.

## Cost and rollout limit

This is an incremental correctness rollout, not an O(page-size) database implementation.
The signature query and hashing still cost O(visible candidates) on every request. A warm
page avoids grouping and prefix rescans; ID slicing costs O(page size), independent of
offset. Cache transfer of the ID tuple is also proportional to tuple size. Cold builds
sort/group the complete set in memory, and concurrent misses can duplicate this work.

Synthetic local measurements (Elixir/OTP, eight schedulers, no SQL/network in the timing):

| candidates | cold unique grouping + sort | warm signature/cache/slice first / middle / last | retained unique ID tuple |
|---|---:|---:|---:|
| 1,000 | 28 ms | 0.55 / 0.47 / 0.59 ms | 8,008 B |
| 10,000 | 286 ms | 5.06 / 5.35 / 4.82 ms | 80,008 B |
| 100,000 | 3,441 ms | 50.86 / 49.22 / 48.16 ms | 800,008 B |

At 100,000 dense copies of one title the cold build was 2,566 ms and warm signature costs
48–50 ms. These are single-run observations, not p95, RSS or production SQL latency.
The old synthetic prefix collector processed 120 / 50,040 / 100,000 unique candidates
for first / middle / last pages, with 1 / 417 / 834 batch calls. The new database regression
checks that first/deep pages use the same bounded query count and no SQL OFFSET, with
123 candidates and actual visibility changes. Existing catalog filter/count tests remain.

Keep production disabled until representative catalog-size and concurrent-load measurements
are acceptable. A revision-backed materialized identity index can remove the per-request
metadata scan and cold cost later. Returning the flag to false restores the older prefix
behavior (including its duplicate-page risk); it does not migrate stored data.
