# Loop progress checkpoint — 2026-05-09 (8 commits in)

Updated at iteration 8 (4-commit cadence). Previous checkpoint covered
commits 1-4 (A1-step1, A5, E7, E3). This update covers commits 5-8.

## Completed (commits 1-8)

**Commits 1-4** (recap from prior checkpoint):
- **A1 step 1/2** (`29ae206`) — SSH connect-path timing instrumentation.
- **A5** (`7d81cc1`) — Sacred-rule guard tests for `shouldResetRunner`.
- **E7** (`2986a85`) — Shell-escape property tests for `sudoWrapped`.
- **E3** (`90ded75`) — 27 redaction property tests + 3 documented gaps.

**Commits 5-8** (this update):
- **G6** (`412cc35`) — Eliminated 2 `try!` sites in `CommandSafety` via
  private `init(unchecked:)`. Force-unwrap audit doc + 17 new tests
  including a public-init round-trip property test. Production now has
  zero `try!`/`as!`/`!!` (only one intentional `fatalError` for
  SwiftData container init).
- **E6** (`91da749`) — Keychain accessibility audit: clean. 5
  source-scan tests lock in single-surface access (`KeychainHelper`
  in Models.swift), strict tier (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`),
  iCloud-sync disabled, no weaker tier present anywhere.
- **A4** (`916f11b`) — SSH command-routing audit doc + 5 new
  `RemoteCommandPlan` tests covering the `direct()` factory, all
  channel variants, `requiringSudo()` value-preservation, direct+sudo,
  structural equality.
- **E5** (this commit) — SSH agent-forwarding audit: dormant by
  default. 3 source-scan tests lock in zero `AgentServerHandler`
  instantiations, zero pipeline wiring, and `forwardAgent: false`
  default with no consumers driving handler installation.

## Perf wins

Still none this round — 8 iterations have all gone into correctness
invariants, security gates, and elimination of latent crash classes.
That is the right ordering: optimize on a foundation of locked-in
behavior. **Net +66 regression tests** since iteration 0:
- NodexCore: 21 → ~63 (Swift Testing + XCTest combined)
- LogicChecks: 90 → 131

## Blockers

- **A1 step 2/2** (real measurements: 50 cold + 50 warm SSH connects
  against `bolyki-vps`) needs a SwiftPM-exec driver since the iOS app
  can't be scripted for 100 connects in a 15-min iteration. Estimated
  ~1 hour standalone — picked up when a longer multi-iteration session
  is feasible.
- **Documented redaction gaps** (URL-embedded creds, Cookie headers,
  AWS access keys, in commit `90ded75`) remain pinned as tripwires.
  Closing them is a small future iteration.

## Next

Strong candidates ordered by 15-min fit:
1. **A7** — channel-reuse regression test (mock-based, asserts single
   connection-id across 10 successive polls within 60s).
2. **E8** — banner handling: pre-KEX SSH banners often leak hostname
   + OS version. Audit display path; redact unless verbose mode.
3. **E4** — sudo prompt detection adversarial fixture (false-positive
   trigger like a script printing `password:` in normal output).
4. **A2** — concurrent fanout audit (read `PollingService` +
   `FeaturePollScheduler`; document parallelism; possible follow-up
   refactor).
5. **F6** — connection leak test via `EmbeddedChannel` (open 100
   connections, close them, assert no orphan channels).
6. **A3** — bcrypt KDF caching (1-2 iterations; needs careful threading:
   in-memory only, idle eviction, never on disk).

Sacred-rule discipline holding: every commit is build-green,
leakage-clean, and named after the rule it protects.
