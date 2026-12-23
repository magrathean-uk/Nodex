# Background alerting

Nodex uses iOS background app refresh to evaluate opted-in servers and deliver local notifications. The phone runs these checks. No server-side monitoring agent or remote push service is part of this path.

## Credential boundary

SSH credentials use `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` in `Nodex/Models/Models.swift`. A locked-device Keychain read cannot supply those credentials. Do not weaken that tier to enable background SSH checks.

`BackgroundProbePlanner` separates the work:

| Check | Execution | Credential requirement |
|---|---|---|
| SSH endpoint reachability | TCP connection from the phone, until the server sends its `SSH-` greeting | None |
| Public-URL HTTP check | HTTP request from the phone | None |
| Threshold, service, container, port and GPU rules | Composite command on the host over SSH | SSH authentication |
| Private or loopback HTTP check | Command on the host over SSH | SSH authentication |

Nothing but the greeting is read and nothing is sent in the reachability check. A port that opens without a greeting counts as unreachable ("the SSH port is open, but SSH does not answer"), because the kernel accepts connections for a hung server and a proxy does so for one that is off.

The addresses of the two HTTP checks are those that the user enters in a Web address rule in Health Rules. The planner treats private address ranges, loopback, link-local addresses, local-style suffixes, and bare hostnames conservatively as on-host checks. Public HTTP checks use the phone's network vantage in the background and the host's vantage in the foreground, so results can differ.

## Wake cycle

`AppViewModel.runBackgroundHealthCheck()` re-arms the next request, skips when there is no network path, and dials up to eight opted-in servers at the same time (`BackgroundRunQueue`), so a silent one delays nobody else. Servers never checked come first, then those checked least recently, so a short run does not always skip the same ones. Having been dialled counts as a turn even when iOS ends the run early. No dial starts after 22 seconds and no check on a host after 18; these are not hard deadlines for an operation already running.

For each server, it probes SSH reachability with an 8-second timeout and one retry after 2 seconds. A refused connection ends the wait early; any other failure may clear while the network settles, so it waits for the timeout. A failed name lookup or a phone without a route says nothing about the server: it counts as not checked, raises no alert and keeps its old state, widget row and check time, and it goes to the back of the order.

The same holds when a private address (see the planner's rule above) does not answer: the phone is probably on another network or without the VPN. The Health Rules screen says so and offers "Alert When Silent" per server, which counts that silence as an outage after all.

Servers that answer go on to their rules, three at a time. The run probes planned public URLs and reads the on-host facts, for at most 10 seconds. The facts command runs on an SSH connection of its own, which is closed afterwards. An unsuccessful or late facts fetch supplies no on-host facts for that cycle. It does not use sudo, so on a server that needs sudo to list its containers a container rule counts as not checked. A server that answered too late for its rules is reported with the rules skipped.

The evaluator suppresses findings for unavailable facts. An unreachable SSH endpoint produces the reachability finding instead of a cascade of port and HTTP failures. Delivery decisions and per-server check times are persisted through `BackgroundAlertStore`: one time for the last check, and one for the last check that evaluated every enabled rule. A server that was deleted, switched off or given other connection details during its check gets neither a widget row nor an alert.

### Refused sign-ins

A background check never shows anything on screen. `HostKeyTrustMode.mayPrompt` is false for it, so a server without a stored host key fails at once, with no prompt and no recorded decision; the Health Rules screen says that the user has to connect once.

A rejected credential and a changed host key each raise one alert through the ordinary delivery policy (`BackgroundSignInRule`) and give the widget row a warning. After a rejected credential, and after a changed key at a public address, later checks do not sign in again: the pause is stored with a hash of the address and credential, so it survives a new launch and ends when either changes or when the user's own connection signs in. A private address can lead to another device on another network, so a changed key there is looked at again in the next run.

## Widget data

Each completed check also writes one row for its server to the health file that the widget reads: server ID, check time, worst status and whether the check was partial. The row is written before notifications are delivered. A server that the run did not finish keeps its old row and time, and the widget treats a row as out of date after an hour. So is a row dated more than a minute ahead of the clock, which any new check replaces. A server without an enabled rule gives a partial row, because only its connection was checked. Turning alerts off for a server or deleting it removes its row, and so does a change of its connection details.

`HealthWidgetCacheWriter` in the app is the only writer. The file is in the App Group `group.com.magrathean.nodexApp.health`, which both the app and the widget extension need in their entitlements; without it the widget has no data. `BackgroundAlertStore` does not use the App Group: it keeps its state in the app's standard defaults.

A tap on the widget opens Settings > Monitoring > Background Checks through the intent route store, so it waits for the App Lock. That list names each server with its last findings and check time; the widget file still holds no names.

## Notifications

`AlertDeliveryPolicy` notifies for new findings and severity escalation. Ongoing findings stay quiet and informational findings do not notify. A one-hour snooze allows a still-firing alert to notify after expiry. Acknowledgement suppresses notification until recovery. Recoveries clear delivered notifications and can post a passive recovery note when enabled, also during a snooze. A finding counts as announced only when iOS accepted the notification; without permission it stays pending, and the Health Rules screen says that notifications are off.

`AlertReNotificationPolicy` holds back repeats: a finding that returns within 10 minutes of its recovery, or a severity that swings back to a level already announced within 10 minutes, does not notify again. A threshold alert keeps firing until the reading is 5% of the threshold below it, so an alert with a limit of 80% ends below 76%.

The baseline rules report any systemd service in the failed state, with one finding for each unit. An acknowledgement of that rule covers the units that were failing at the time, so another unit that fails later still notifies; a snooze covers the whole rule. When a rule is removed, switched off or changed, its stored alerts and delivered notifications clear without a recovery note, because nobody measured that the fault is gone.

The pure policy maps critical severity to a time-sensitive category, but `NotificationService` currently delivers that category as active. The app entitlements file contains no time-sensitive notification entitlement. Do not describe the current app as delivering critical or time-sensitive alerts.

Foreground reconciliation uses the same delivery policy to update state and clear recovered notifications without posting new alerts.

## Scheduling limits

The app requests an earliest start 15 minutes later. That value is a request, not a promised interval. iOS controls background execution, and device conditions can delay or prevent a wake. Check the per-server last-check time to determine what was actually probed.

Phone-side probes do not require SSH secrets. On-host checks depend on available authentication and host tools. Large server lists may exhaust the loop budget before every server is checked. Missing tools can make facts unavailable, which must not be treated as a measured failure. Background checks do not provide continuous paging or a guaranteed response time.

## Code and validation

- `Packages/NodexCore/Sources/NodexCore/BackgroundAlertingPolicy.swift`: planning, evaluation and delivery decisions. `BackgroundHostFactsPolicy.swift`, `BackgroundRunQueue.swift` and `BackgroundSignInPolicy.swift` beside it: the on-host command and its parser, the order of work in a run, and refused sign-ins.
- `Nodex/Services/Monitoring/ExternalProbe.swift`: credential-free phone-side probes.
- `Nodex/App/AppViewModel+BackgroundAlerts.swift`: scheduling and the wake cycle.
- `Nodex/App/HealthWidgetCacheWriter.swift` and `Nodex/Shared/HealthWidgetCache.swift`: writer and reader of the widget file.
- `Nodex/App/BackgroundAlertStore.swift` and `NotificationService.swift`: local state and delivery.
- `Nodex/App/NodexApp.swift` and `Info.plist`: background task registration.
- `QA/LogicChecks/Tests/NodexLogicChecksTests/BackgroundAlertingPolicyTests.swift` and `BackgroundAlertingChecksTests.swift`: policy and source-contract checks.

Run the fast checks in [CONTRIBUTING.md](../../.github/CONTRIBUTING.md), then the background-alert steps in [the release checklist](../../QA/ReleaseSmokeChecklist.md). Tests of policies and source shape do not establish real-device scheduling or host compatibility.
