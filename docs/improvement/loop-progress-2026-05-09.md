# Loop progress checkpoint — 2026-05-09 (4 commits in)

## Completed

- **A1 step 1/2** (`29ae206`) — SSH connect-path timing instrumentation. Pure aggregator in NodexCore + thread-safe recorder folded into `SSHDiagnosticLog` (env-flag gated; zero footprint when off; one `Foundation.ProcessInfo` lookup at end-of-connect, qualified to dodge the local Nodex `ProcessInfo` struct). 10 unit tests.
- **A5** (`7d81cc1`) — Sacred-rule guard tests for `shouldResetRunner`. Auth + parse failures never reset (per `docs/SSH_COMMAND_PIPELINE.md:16`). 3 new tests, ~10 assertions covering all reset triggers + the named sacred-rule guard.
- **E7** (`2986a85`) — Shell-escape property tests for `sudoWrapped`. Formula across 15 real-world inputs + empty/whitespace edges + real `/bin/sh -c` round-trip via `Process` for 8 cases (incl. canonical nested-single-quote `it'\''s`). Asserts `-S`/`-A`/`--password` NEVER leak.
- **E3** (this iteration) — 27 redaction property tests covering keyword/separator/case combos, `Authorization: Bearer` (200-char JWT), OpenSSH/RSA/ED25519 PRIVATE KEY blocks (incl. embedded-in-log), public keys (ssh-rsa, ssh-ed25519, ecdsa-*), `SHA256:` fingerprints, idempotency, no-leak sweep, plus 3 documented-gap tripwires.

## Perf wins

None this round — focus has been correctness invariants and security gates rather than speedups. Net **+43 regression guards** (NodexCore 21→31, LogicChecks 90→123). Every commit's diff strengthens redaction, escape correctness, or sacred-rule enforcement against future regressions.

## Blockers

- **A1 step 2/2** (real measurements: 50 cold + 50 warm SSH connects against `bolyki-vps`) needs a SwiftPM-exec driver since the iOS app can't be scripted for 100 connects in a single 15-min iteration. Estimated ~1 hour standalone — picked up when a longer multi-iteration session is feasible.
- **Documented redaction gaps** (URL-embedded creds, Cookie headers, AWS access keys) are pinned as tripwire tests. Closing them is a small future iteration if priority warrants.

## Next

Strong candidates ordered by 15-min fit:
1. **A7** — channel-reuse regression test (mock-based, asserts single connection-id across 10 successive polls within 60s).
2. **A2** — concurrent fanout audit (read `PollingService` + `FeaturePollScheduler`; document whether per-host metrics fan out across channels in parallel; possible follow-up refactor).
3. **G6** — force-unwrap audit (grep `try!`, `as!`, bare `!` in production sources; replace obvious unsafe sites; document each remaining one).
4. **A3** — bcrypt KDF caching (concrete perf win; 1-2 iterations because needs careful threading: in-memory only, idle eviction, never on disk).
5. **F7** — subscription policy tests (paywall state machine in `Nodex/Services/Subscription/` + NodexCore policy; trial→active, active→expired, restore happy/sad).

Sacred-rule discipline holding: every commit is build-green, leakage-clean, and named after the rule it protects.
