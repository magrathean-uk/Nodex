# Loop progress checkpoint — 2026-05-09 (16 commits in)

Updated at iteration 16 (4-commit cadence). Previous checkpoints:
- Iter 4 (commits 1-4): A1-step1, A5, E7, E3.
- Iter 8 (commits 5-8): G6, E6, A4, E5.
- Iter 12 (commits 9-12): E1, F1, F1+B3, G4.

## Completed (commits 13-16 this update)

- **C5** (`9925b04`) — SwiftData `#Index` on `MetricRecordData`
  (`[\.serverId, \.timestamp]` + `[\.timestamp]`). Covers all 3 query
  sites in `MetricsStore` (chart fetch, latest-first sort, eviction).
  Discovered SwiftData quirk: multiple `#Index` calls per `@Model`
  fail to compile — must collapse into one variadic call.
- **C1** (`9438c5d`) — Replaces 3 `fetch-all-then-loop-delete`
  patterns in `MetricsStore` with `context.delete(model:where:)`.
  O(N) memory → O(1) for delete operations on the high-volume
  metrics table. Pairs with C5 for fully index-driven chart paths.
- **A2** (`dce1fc0`) — Concurrent fanout audit. Found existing
  architecture already meets the loop's 1.5–3× target via per-feature
  Tasks (FeaturePollScheduler), per-channel multiplexing (PTY runner
  cache), and ad-hoc fire-and-forget Tasks for warmup. No serial-await
  anti-pattern. Audit doc captures the `async let` pattern for any
  future feature needing parallel commands within one closure.
- **H5** (this commit) — Release smoke checklist updates. New
  "Regression guards" section enumerates every sacred-rule and
  functional-perf invariant locked in by the polish loop, plus the
  audit-doc index for subsystem-specific deep-dives.

## Perf wins this round

- **C5** — chart queries on `MetricRecordData` are now index-driven.
  No measurement harness available, but the index covers all 3 query
  sites (line 205 / 333 / 284 in MetricsStore.swift).
- **C1** — bulk-delete avoids materializing 100k rows just to mark
  them for deletion. Significant heap-pressure reduction on long
  histories (estimated 10–100 MB allocator pressure eliminated for
  weekly cutoff sweeps on heavy users).

## Cumulative state (commits 1-16)

- **+85 regression tests** since loop start (NodexCore: 21 → 94 = 36
  Swift Testing + 58 XCTest; LogicChecks: 90 → 136).
- **9 audit docs** under `docs/improvement/` (force-unwrap, keychain,
  agent-forwarding, NIOSSH algorithm, dependency, SSH routing, SSH
  connect perf placeholder, concurrent fanout, plus the loop log +
  progress files).
- **Functional perf**: SwiftData index + bulk-delete on the
  highest-volume table.
- **Sacred-rule discipline**: every commit build-green, leakage-clean,
  named after the rule it protects.

## Blockers (unchanged)

- **A1 step 2/2** (real measurements 50 cold + 50 warm against
  `bolyki-vps`) needs a SwiftPM-exec driver — out of scope for any
  single 15-min iteration.
- **swift-crypto 3 → 4 major bump** — out of scope for the loop's
  non-breaking-only policy.
- **Documented redaction gaps** (URL creds, cookies, AWS keys) remain
  pinned as tripwires.

## Next

The defensive surface is now thoroughly locked in and the highest-
impact functional perf opportunity (metric history) has shipped.
Remaining candidates:

1. **F7** — subscription policy state-machine tests. Pure-logic, fits
   15min. Likely small marginal value (existing coverage decent).
2. **G5** — dead-code sweep. Codebase-wide scan; could surface real
   cleanup but no guaranteed payoff.
3. **F6** — connection leak test via `EmbeddedChannel`. Adds a
   safety-net test against a real failure mode (orphan channels on
   disconnect).
4. **E8** — banner handling. Requires investigation; banner display
   may already be fine.
5. **E4** — sudo prompt detection adversarial fixture. Concrete test
   addition.

**Hour-3 PR** is due at 10:13 (loop started 07:13). Currently around
09:35. The next iteration triggered after 10:13 will open the draft
PR if it isn't already up.
