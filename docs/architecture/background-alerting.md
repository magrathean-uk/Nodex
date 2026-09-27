# Background alerting

Nodex uses iOS background app refresh to evaluate opted-in servers and deliver local notifications. The phone runs these checks. No server-side monitoring agent or remote push service is part of this path.

## Credential boundary

SSH credentials use `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` in `Nodex/Models/Models.swift`. A locked-device Keychain read cannot supply those credentials. Do not weaken that tier to enable background SSH checks.

`BackgroundProbePlanner` separates the work:

| Check | Execution | Credential requirement |
|---|---|---|
| SSH endpoint reachability | TCP connection from the phone | None |
| Public-URL HTTP check | HTTP request from the phone | None |
| Threshold, service, port and GPU rules | Composite command on the host over SSH | SSH authentication |
| Private or loopback HTTP check | Command on the host over SSH | SSH authentication |

The planner treats private address ranges, loopback, link-local addresses, local-style suffixes, and bare hostnames conservatively as on-host checks. Public HTTP checks use the phone's network vantage in the background and the host's vantage in the foreground, so results can differ.

## Wake cycle

`AppViewModel.runBackgroundHealthCheck()` re-arms the next request, skips when there is no network path, and processes opted-in servers sequentially. The loop checks a 22-second run budget before starting another server; this is not a per-server budget or a hard deadline for an operation already running.

For each server, it probes SSH reachability with an 8-second timeout and one retry after 2 seconds. When reachable, it runs planned public HTTP probes concurrently and attempts on-host facts through the existing SSH transport. An unsuccessful facts fetch supplies no on-host facts for that cycle. It does not prompt for credentials or use sudo.

The evaluator suppresses findings for unavailable facts. An unreachable SSH endpoint produces the reachability finding instead of a cascade of port and HTTP failures. Delivery decisions and per-server check times are persisted through `BackgroundAlertStore`.

## Notifications

`AlertDeliveryPolicy` notifies for new findings and severity escalation. Ongoing findings stay quiet and informational findings do not notify. A one-hour snooze allows a still-firing alert to notify after expiry. Acknowledgement suppresses notification until recovery. Recoveries clear delivered notifications and can post a passive recovery note when enabled.

The pure policy maps critical severity to a time-sensitive category, but `NotificationService` currently delivers that category as active. The app entitlements file contains no time-sensitive notification entitlement. Do not describe the current app as delivering critical or time-sensitive alerts.

Foreground reconciliation uses the same delivery policy to update state and clear recovered notifications without posting new alerts.

## Scheduling limits

The app requests an earliest start 15 minutes later. That value is a request, not a promised interval. iOS controls background execution, and device conditions can delay or prevent a wake. Check the per-server last-check time to determine what was actually probed.

Phone-side probes do not require SSH secrets. On-host checks depend on available authentication and host tools. Large server lists may exhaust the loop budget before every server is checked. Missing tools can make facts unavailable, which must not be treated as a measured failure. Background checks do not provide continuous paging or a guaranteed response time.

## Code and validation

- `Packages/NodexCore/Sources/NodexCore/BackgroundAlertingPolicy.swift`: planning, fact parsing, evaluation and delivery decisions.
- `Nodex/Services/Monitoring/ExternalProbe.swift`: credential-free phone-side probes.
- `Nodex/App/AppViewModel+BackgroundAlerts.swift`: scheduling and the wake cycle.
- `Nodex/App/BackgroundAlertStore.swift` and `NotificationService.swift`: local state and delivery.
- `Nodex/App/NodexApp.swift` and `Info.plist`: background task registration.
- `QA/LogicChecks/Tests/NodexLogicChecksTests/BackgroundAlertingPolicyTests.swift` and `BackgroundAlertingChecksTests.swift`: policy and source-contract checks.

Run the fast checks in [CONTRIBUTING.md](../../.github/CONTRIBUTING.md), then the background-alert steps in [the release checklist](../../QA/ReleaseSmokeChecklist.md). Tests of policies and source shape do not establish real-device scheduling or host compatibility.
