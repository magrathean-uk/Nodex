# Background alerting

Nodex evaluates health rules in the background via `BGAppRefreshTask` and
delivers local notifications. No backend, no remote push, no telemetry — the
phone itself is the prober.

## The security constraint that shapes the design

SSH credentials live at `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
(`Nodex/Models/Models.swift`, guarded by `KeychainAccessibilityChecksTests`).
A background wake on a locked device **cannot** read them, so it cannot
authenticate. This is deliberate and must never be weakened for this feature.

Rules therefore split into two tiers (`BackgroundProbePlanner` in NodexCore):

| Tier | Rules | How it runs | Locked device |
|---|---|---|---|
| Phone-side | implicit SSH reachability; `httpCheck` with a public URL | TCP dial / URLSession from the phone (`ExternalProbe`) | works |
| On-host | `threshold`, `serviceFailed`, `portClosed`, `gpuThreshold`, `httpCheck` with loopback/private URL | one composite SSH command (`BackgroundHostFactsPolicy`) | silently skipped |

Private/loopback URL detection is conservative: RFC1918, loopback,
link-local, CGNAT (covers Tailscale), IPv6 ULA/link-local, `.local`-style
suffixes, and bare hostnames all stay on-host, where semantics match the
foreground "Evaluate Now" path exactly.

Fail-safe invariant: **fewer facts mean fewer findings, never false ones.**
`BackgroundCheckEvaluator` emits only the single reachability finding when the
SSH endpoint is down (no port/HTTP spam from a dead path) and skips on-host
rules entirely when on-host facts were not gathered.

## One wake cycle

`AppViewModel.runBackgroundHealthCheck()`:

1. Re-arm the next `BGAppRefreshTask` first (a failure below never kills the chain).
2. Skip silently when the phone has no network path (`NWPathMonitor` one-shot).
3. Per opted-in server (sequential, ~22 s budget):
   - TCP-dial the SSH endpoint (8 s timeout, one retry after 2 s to keep
     transient blips from paging).
   - Run phone-side HTTP probes concurrently.
   - If reachable and on-host rules exist, attempt the composite facts command
     over the existing SSH transport (`MonitoringService.fetchBackgroundHostFacts`).
     A locked Keychain makes auth throw → treated as "no facts this cycle".
   - `BackgroundCheckEvaluator` → `AlertDeliveryPolicy.decide` → post/clear
     notifications.
4. Persist firing/override state (`BackgroundAlertStore`, app-group defaults).

## Delivery semantics (`AlertDeliveryPolicy`, fully unit-tested)

- Notify on **new** findings and **severity escalations**; ongoing findings
  stay quiet. `.info` tracks but never notifies.
- **Snooze** (notification action, 1 h): suppressed and dropped from firing
  state, so a still-firing alert re-notifies once the snooze expires.
- **Acknowledge** (notification action): suppressed but kept in firing state;
  clears automatically when the rule recovers.
- Recoveries always clear the delivered notification; a passive "Recovered"
  note posts when `notifyRecoveries` is on.
- Severity → interruption level: warning = active, critical = time-sensitive
  (entitlement in `Nodex.entitlements`).

## Honest cadence

`BGAppRefreshTask` is opportunistic: iOS typically grants slots every one to a
few hours depending on usage patterns. This is periodic checking, not paging.
The UI says so ("works even while it is locked" only for phone-side checks)
and shows the last background check time.

## Pieces

- NodexCore: `BackgroundAlertingPolicy.swift` (planner, evaluator, delivery
  policy, severity mapping, persisted state, host-facts command/parser).
- App: `Nodex/Services/Monitoring/ExternalProbe.swift` (credential-free; no
  SwiftUI/NIOSSH — source-scan-guarded), `Nodex/App/BackgroundAlertStore.swift`,
  `Nodex/App/NotificationService.swift`, `Nodex/App/AppViewModel+BackgroundAlerts.swift`.
- Registration: `.backgroundTask(.appRefresh(...))` in `NodexApp`; identifier
  in `Nodex/App/Info.plist` (merged with the generated Info.plist via
  `INFOPLIST_FILE` + `GENERATE_INFOPLIST_FILE=YES`).
- Foreground catch-up: `sceneDidBecomeActive` reconciles the current server's
  state through the same policy without posting notifications.
- Rules UI (`HealthRulesToolView`): per-server toggle, per-rule
  "Background"/"Unlocked" chips, last-run line.
- Tests: `BackgroundAlertingPolicyTests` (52) + `BackgroundAlertingChecksTests`
  (source scans: identifier consistency, probe-layer purity, no sudo in the
  background cycle).

## Distro validation

`BackgroundHostFactsPolicy.command`/`.parse` were exercised end-to-end against
real Linux userlands (Docker via colima, host kernel — so `/proc` and `df` are
real), running the *actual* generated command and feeding raw output back
through the *actual* parser:

| Userland | cpu | mem | disk | ports | systemctl |
|---|---|---|---|---|---|
| Debian 12, Ubuntu 24.04, Fedora 41, AlmaLinux 9, openSUSE Leap 15 (GNU coreutils) | ✓ | ✓ | ✓ | base images ship neither `ss` nor `netstat` → `PORTS_UNAVAILABLE` → `portClosed` suppressed (fail-safe) | absent on minimal images → empty → no false alarm |
| Alpine 3.20, busybox (busybox coreutils) | ✓ | ✓ | ✓ (`busybox df -B1 -P` honored) | busybox `netstat` present; with a real listener, `openPorts` correctly captured (443 parsed, 22 → closed) | n/a |
| Alpine + `iproute2` | ✓ | ✓ | ✓ | `ss -H -ltn` path: listener on 443 correctly parsed | n/a |
| AlmaLinux 9 + systemd PID1 (`--privileged`) | ✓ | ✓ | ✓ | — | real `systemctl --failed` with an injected failed unit → `failedServices` parsed |

The fail-safe coverage logic (ports/HTTP) demonstrably prevented false alarms
on minimal images. Notably Debian/Ubuntu base images ship neither curl nor
wget, so on-host `httpCheck` returns `unavailable` (omitted, not a false fail);
prefer phone-side (public-URL) HTTP checks, which the planner already routes
externally.

## Known limits (v1)

- On-host rules check only while the device happens to be unlocked at wake;
  the foreground catch-up closes the gap on return.
- Multi-server checks run sequentially within the ~30 s window; very large
  fleets may not all be probed every cycle (time-budget guard stops cleanly).
- Public-URL HTTP checks run from the phone's vantage in the background and
  from the server's vantage in the foreground; geo/firewall differences can
  differ between the two. The per-rule chip marks which applies.
- Background alerting is not premium-gated yet; that boundary is a product
  decision (`PremiumGatePolicy`) deliberately left unchanged.
