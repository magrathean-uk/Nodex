# Loop progress checkpoint — 2026-05-09 (12 commits in)

Updated at iteration 12 (4-commit cadence). Previous checkpoints:
- Iter 4 (commits 1-4): A1-step1, A5, E7, E3 — instrumentation +
  sacred-rule guards + escape + redaction.
- Iter 8 (commits 5-8): G6, E6, A4, E5 — force-unwrap elimination,
  Keychain audit, routing audit, agent-forwarding dormancy.

## Completed (commits 9-12 this update)

- **E1** (`4d6ccf7`) — NIOSSH algorithm-allowlist tests + audit. Locks
  in inherited modern-only defaults (AES-GCM 256/128, Curve25519 +
  NIST P-256/384/521). 3 source-scan tests trip on a NIOSSH-bump that
  adds a weak scheme OR an executor override.
- **F1** (`92e6402`) — `__NODEX_STATUS__` marker sacred-rule guard. 12
  XCTest methods on `CommandStatusParser` (was wholly untested) +
  2 source-scan tests. Locks marker shape, exit-code range
  (-1 + 0...255), backwards-search semantics.
- **F1+B3** (`d43d5d4`) — `MetricPersistencePolicy` +
  `HistoryDecimationPolicy` backfill. Both NodexCore policies on the
  metrics hot path had zero direct coverage. 19 new tests covering
  shouldPersist (NaN rejection, interval gates, percent-delta) +
  decimation bucket boundaries (10s/60s/300s/900s).
- **G4** (this commit) — Dependency audit. swift-nio current (2.99.0),
  swift-crypto on 3.15.1 (latest 4.5.0 — major bump out-of-scope for
  loop, deferred to user). Vendored swift-nio-ssh tripwire is
  E1's `NIOSSHAlgorithmAllowlistTests`.

## Perf wins

Still none — 12 iterations all on correctness invariants, security
gates, regression tripwires, and dependency hygiene. Net **+85
regression tests** since loop start (NodexCore: 21 → 58 XCTest
+ 36 ST = 94; LogicChecks: 90 → 136). Foundation is now thoroughly
locked in for the perf push that follows.

## Blockers

- **A1 step 2/2** (real measurements 50 cold + 50 warm against
  `bolyki-vps`) needs a SwiftPM-exec driver since the iOS app can't
  be scripted in a 15-min iteration. Estimated ~1 hour standalone.
- **swift-crypto 3 → 4 major bump** (G4 finding) — out of scope for
  the autonomous loop's non-breaking policy. Needs user review of
  RSAKeySupport API drift + Swift toolchain floor.
- **Documented redaction gaps** (URL creds, cookies, AWS keys, in
  commit `90ded75`) remain pinned as tripwires.

## Next

Loop has thoroughly covered the defensive surface. Strong candidates
remaining, ordered by 15-min fit:

1. **A7** — channel-reuse regression test (mock-based, asserts single
   connection-id across 10 successive polls within 60s).
2. **E8** — banner handling: pre-KEX banners often leak hostname +
   OS version; redact unless verbose mode.
3. **E4** — sudo prompt detection adversarial fixture.
4. **A2** — concurrent fanout audit (read polling code, document
   parallelism, propose refactor).
5. **F6** — connection leak test via `EmbeddedChannel` (open 100,
   close, assert no orphan channels).
6. **F7** — subscription policy state-machine tests.
7. **G5** — dead-code sweep (unused private decls, unused imports).

**Hour-3 PR** is due at ~10:13 (loop started 07:13). Threaded into
the wakeup prompt as a conditional task. Once the PR is open,
reviewer takes over.
