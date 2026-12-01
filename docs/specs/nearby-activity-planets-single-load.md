---
status: SPEC_READY
kind: implementation
open_questions: none
spec_version: 1
spec_id: nearby-activity-planets-single-load
areas: [lib]
base_branch: main
base_commit: d086cc93f60160e41df2b42ccbdf3abae713be7f
prepared_at: 2026-12-01T06:49:26Z
---

# Objective

The skyhook planet table is loaded from its file once per node, even when several processes ask for a planet at the same moment before it is cached, so a missing or invalid file produces one error log instead of one per concurrent caller.

# Current behavior

`WandererApp.NearbyActivity.Planets` (`lib/wanderer_app/nearby_activity/planets.ex`) keeps the planet table in `:persistent_term` under `{Planets, :table}`. The private `table/0` reads the term and, when it is absent, calls `load(path())` and stores the result (an empty map on failure, so a broken file is not retried). The check and the store are not coordinated: two LiveView processes that call `Planets.get/1` or `Planets.name/2` (through `NearbyActivity.pocket/2`) before the term exists both call `load/1`, and with a missing or invalid file both log `[NearbyActivity] cannot load skyhook planets from …`. With a valid file both parse the 146 KB JSON and both write the term.

# Required behavior

1. When the table is not cached yet, concurrent callers on the same node cause exactly one `load/1` of the file; the others wait for it and use the stored result.
2. A missing or invalid file is logged exactly once per node, however many callers arrive concurrently or later; every caller gets `nil` for any planet (an empty table), as now.
3. Once the table is stored, a lookup reads `:persistent_term` only: no lock, message or process call on the hot path.
4. `get/1`, `name/2`, `put_table/1`, `load/1` and `roman/1` keep their signatures and results.
5. A caller that crashes or is killed while loading does not leave the table permanently unloadable: a later caller can still load it.

# Acceptance criteria

AC1. Missing file, table not cached, 50 processes call `Planets.get/1` at the same moment — every call returns `nil`, and the captured log contains `cannot load skyhook planets` exactly once.
AC2. Invalid JSON file, same concurrent start — every call returns `nil`, one error log line.
AC3. Valid bundled file, table not cached, 50 concurrent callers of `Planets.get(40_013_231)` — every call returns the same planet map as the existing "reads a planet from the bundled file" test.
AC4. After the table is cached (by a first call or by `put_table/1`), further calls with the configured path pointing at a missing file return results from the cached table and log nothing.
AC5. Repeated sequential `NearbyActivity.pocket/2` calls with a missing file still log once (the existing test "a missing file is logged once across repeated pocket requests" stays green).
AC6. A process that is killed while it holds the load (simulated, e.g. a `load` that the test can block) — after it dies, the next caller loads the table and gets correct results (no deadlock, no permanent empty table caused by the crash).
AC7. Existing `planets_test.exs`, `nearby_activity_test.exs` and `map_nearby_activity_event_handler_test.exs` tests stay green unchanged, except for added tests.

# Constraints

- Only fork files change: `lib/wanderer_app/nearby_activity/planets.ex` and `test/unit/nearby_activity/planets_test.exs`. No upstream files (no edits of `application.ex` or supervision trees), no new processes in the supervision tree, no migrations, no new dependencies.
- The lock, if one is used, is local to the node (other cluster nodes load their own copy; a cluster-wide lock is not needed).
- Simplest mechanism that satisfies the behavior; no new module.

# Non-goals

- Loading the table eagerly at application start (would need an upstream edit).
- Retrying a failed load later in the same node's life: a missing file stays an empty table until restart, as now.
- Changes to the planet data file, its generator or the widget.

# Decisions

none

# Assumptions

- A node-local lock around the cold path (for example `:global.trans/3` with `[node()]`, which releases the lock when the holder dies) is an acceptable "simplest mechanism"; the implementer may choose another standard OTP primitive that meets AC1–AC6 without a new supervised process.
- AC6 is forced without a production test seam: the test takes the same node-local lock the cold path uses from a separate process (for `:global`, the same resource id with that process as requester), starts a caller that blocks on it, kills the holder, and checks that the caller then loads the table. A test-only loader hook in application env is not added.
- The concurrent tests start callers behind a barrier so they reach the cold path together; the implementer confirms the concurrent test fails (more than one log line) on the current code, or records in a Ruling why the race cannot be forced in a test.

# Affected components

lib:
- `lib/wanderer_app/nearby_activity/planets.ex` — the cold path of `table/0` loads under a node-local lock and re-checks the term inside it.
- `test/unit/nearby_activity/planets_test.exs` — tests for AC1–AC4 and AC6.

# Verification requirements

- `scripts/verify` green: `mix format` on the touched files, `mix compile --warnings-as-errors`, `mix test` (including `test/unit/nearby_activity/`).
- Tests that stay green: the whole `test/unit/nearby_activity/planets_test.exs` (including "a missing file is logged once across repeated pocket requests"), the pocket tests in `test/unit/nearby_activity/nearby_activity_test.exs` and `test/unit/nearby_activity/map_nearby_activity_event_handler_test.exs`.
- No runtime check in the browser: nothing user-visible changes; the behavior is a log count and a load count on the server.

# Definition of done

- `scripts/verify` green; reviewer verdict PASS on the final commit; no unrelated changes.
- lib: formatted (only the touched files), compiles with `--warnings-as-errors`, `mix test` green; no migrations, resource snapshots or new Ash resources.

# Sources

- Snapshot: `.agents/state/base/d086cc93f601` (origin/main d086cc93).
- Read: `lib/wanderer_app/nearby_activity/planets.ex`, `lib/wanderer_app/nearby_activity.ex` (callers `Planets.get/1`, `Planets.name/2` in pocket rows), `test/unit/nearby_activity/planets_test.exs`, `docs/specs/nearby-activity-widget.md` (review finding F3 left this race unfixed), `AGENTS.md`.
- Deduplication: no open PRs; `docs/specs` has nearby-activity-widget and nearby-activity-disabled-one-request (neither covers this); no other runs.
- Issues: #3
- Vector: Nearby-activity widget PR workflow
- Spec review: PASS, rounds: 1, fixed: none, rejected: none, open: none
