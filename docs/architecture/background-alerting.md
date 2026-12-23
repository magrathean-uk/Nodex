# Background alerting

Nodex uses iOS background app refresh to evaluate opted-in servers and deliver local notifications. The phone runs these checks. No server-side monitoring agent or remote push service is part of this path.

## Credential boundary

SSH credentials use `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` in `Nodex/Models/Models.swift`. A locked-device Keychain read cannot supply those credentials. Do not weaken that tier to enable background SSH checks.

`BackgroundProbePlanner` separates the work:

| Check | Execution | Credential requirement |
|---|---|---|
| SSH endpoint reachability | TCP connection from the phone | None |
| Public-URL HTTP check | HTTP request from the phone | None |
| Threshold, service, container, port and GPU rules | Composite command on the host over SSH | SSH authentication |
| Private or loopback HTTP check | Command on the host over SSH | SSH authentication |

The planner treats private address ranges, loopback, link-local addresses, local-style suffixes, and bare hostnames conservatively as on-host checks. Public HTTP checks use the phone's network vantage in the background and the host's vantage in the foreground, so results can differ.

## Wake cycle

`AppViewModel.runBackgroundHealthCheck()` re-arms the next request, skips when there is no network path, and processes opted-in servers one after another. Servers never checked come first, then those checked least recently, so a short run does not always skip the same ones. Leading a run counts as a turn even when iOS ends it early, so one slow server cannot hold the first place. The loop checks a 22-second run budget before starting another server; this is not a per-server budget or a hard deadline for an operation already running.

For each server, it probes SSH reachability with an 8-second timeout and one retry after 2 seconds. A refused connection ends the wait early; any other failure may clear while the network settles, so it waits for the timeout. A failed name lookup or a phone without a route says nothing about the server: it counts as not checked, raises no alert and keeps its old state, widget row and check time, and it goes to the back of the order. When reachable, it runs planned public HTTP probes concurrently and attempts on-host facts through the existing SSH transport, for at most 10 seconds. An unsuccessful or late facts fetch supplies no on-host facts for that cycle. It does not prompt for credentials or use sudo.

Container rules read the plain user's container list. On a server that needs sudo for it the rule counts as not checked, because background checks never use sudo.

The evaluator suppresses findings for unavailable facts. An unreachable SSH endpoint produces the reachability finding instead of a cascade of port and HTTP failures. Delivery decisions and per-server check times are persisted through `BackgroundAlertStore`.

## Widget data

Each completed check also writes one row for its server to the health file that the widget reads: server ID, check time, worst status and whether the check was partial. The row is written before notifications are delivered. A server that the run did not finish keeps its old row and time, and the widget treats a row as out of date after an hour. Turning alerts off for a server or deleting it removes its row, and so does a change of its connection details.

`HealthWidgetCacheWriter` in the app is the only writer. The file is in the App Group `group.com.magrathean.nodexApp.health`, which both the app and the widget extension need in their entitlements; without it the widget has no data. `BackgroundAlertStore` does not use the App Group: it keeps its state in the app's standard defaults.

A tap on the widget opens Settings > Monitoring > Background Checks through the intent route store, so it waits for the App Lock. That list names each server with its last findings and check time; the widget file still holds no names.

## Notifications

`AlertDeliveryPolicy` notifies for new findings and severity escalation. Ongoing findings stay quiet and informational findings do not notify. A one-hour snooze allows a still-firing alert to notify after expiry. Acknowledgement suppresses notification until recovery. Recoveries clear delivered notifications and can post a passive recovery note when enabled.

The baseline rules report any systemd service in the failed state, with one finding for each unit. An acknowledgement of that rule covers the units that were failing at the time, so another unit that fails later still notifies; a snooze covers the whole rule. When a rule is removed, switched off or changed, its stored alerts and delivered notifications clear without a recovery note, because nobody measured that the fault is gone.

The pure policy maps critical severity to a time-sensitive category, but `NotificationService` currently delivers that category as active. The app entitlements file contains no time-sensitive notification entitlement. Do not describe the current app as delivering critical or time-sensitive alerts.

Foreground reconciliation uses the same delivery policy to update state and clear recovered notifications without posting new alerts.

## Scheduling limits

The app requests an earliest start 15 minutes later. That value is a request, not a promised interval. iOS controls background execution, and device conditions can delay or prevent a wake. Check the per-server last-check time to determine what was actually probed.

Phone-side probes do not require SSH secrets. On-host checks depend on available authentication and host tools. Large server lists may exhaust the loop budget before every server is checked. Missing tools can make facts unavailable, which must not be treated as a measured failure. Background checks do not provide continuous paging or a guaranteed response time.

## Code and validation

- `Packages/NodexCore/Sources/NodexCore/BackgroundAlertingPolicy.swift`: planning, fact parsing, evaluation and delivery decisions.
- `Nodex/Services/Monitoring/ExternalProbe.swift`: credential-free phone-side probes.
- `Nodex/App/AppViewModel+BackgroundAlerts.swift`: scheduling and the wake cycle.
- `Nodex/App/HealthWidgetCacheWriter.swift` and `Nodex/Shared/HealthWidgetCache.swift`: writer and reader of the widget file.
- `Nodex/App/BackgroundAlertStore.swift` and `NotificationService.swift`: local state and delivery.
- `Nodex/App/NodexApp.swift` and `Info.plist`: background task registration.
- `QA/LogicChecks/Tests/NodexLogicChecksTests/BackgroundAlertingPolicyTests.swift` and `BackgroundAlertingChecksTests.swift`: policy and source-contract checks.

Run the fast checks in [CONTRIBUTING.md](../../.github/CONTRIBUTING.md), then the background-alert steps in [the release checklist](../../QA/ReleaseSmokeChecklist.md). Tests of policies and source shape do not establish real-device scheduling or host compatibility.
