# Nodex iOS 27.2 health check

18 November 2026 UTC. Source revision `386d6d3`.

## Build and tests

**Build passed.** Xcode 27.2 (27B52), iOS Simulator SDK 27.2 (24B8118), `Nodex Dev` scheme. The built app still declares iOS 26.0 as its minimum. The destination was an iPhone 17 Pro on iOS 27.2 (24B8117).

| Check | Passed |
| --- | ---: |
| `swift test --package-path Packages/NodexCore` | 167 (93 XCTest, 74 Swift Testing) |
| `swift test --package-path QA/LogicChecks` | 308 |

Both suites ran on macOS with Swift 6.4.2 and reported zero failures. UI tests were skipped in the initial pass; see the simulator walk for the later capture run.

Each test, build and simulator command ran inside `hostload.sh run`. SwiftPM scratch and DerivedData were under `$CLEAN_DEV_BUILDS/ios27-health`. The environment supplied the paths because the sibling build helper was absent and Clean Development 1.0 no longer has a `run` command.

```sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination "platform=iOS Simulator,id=$sim_udid" \
  -derivedDataPath "$CLEAN_DEV_BUILDS/ios27-health/DerivedData" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE/Nodex" \
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build
```

## Simulator walk

**Launch passed.** Used `xcrun simctl install`, `xcrun simctl launch` and `xcrun simctl io "$sim_udid" screenshot` headless. The UI test reset flags opened onboarding. A synthetic server passed through the existing migration input opened Overview in its offline state. The two simulators used in that pass were shut down and deleted.

The later capture used revision `e82a2ae` and a separate iPhone 17 Pro on iOS 27.2. Four temporary UI tests passed using demo mode and the Dev scheme's local US StoreKit fixture. The simulator was shut down and deleted; no live SSH tests ran. [UI test result](/Users/bolyki/dev/machine/records/nodex/ios27-ui-captures.xcresult)

A 19 November follow-up rebuilt `Nodex Dev` and passed the server-detail and tmux capture tests on an iPhone 17 Pro running iOS 27.2. Selecting Fedora changed the Distribution row and its accessibility value from Debian to Fedora. LogicChecks passed all 308 tests, and the disposable simulator was shut down and deleted. [UI test result](/Users/bolyki/dev/machine/records/nodex/ios27-ui-fixes.xcresult)

- Onboarding fitted in both appearances. The solid blue **Get Started** button and full-width footer look heavy next to Liquid Glass. Try the system glass-prominent button style and a lighter footer tint. [Light](/Users/bolyki/dev/machine/records/nodex/ios27-screens/onboarding-light.png) · [Dark](/Users/bolyki/dev/machine/records/nodex/ios27-screens/onboarding-dark.png)
- Overview's floating tab bar and toolbar rendered cleanly. The offline pill and two status cards repeat the same state. Combine the status cards and keep **Connect** beside the explanation. [Overview](/Users/bolyki/dev/machine/records/nodex/ios27-screens/server-home-light.png)
- Settings repeats the server name and connection state in the status card and server list. Fold the status into the server row to make the page less crowded. [Settings](/Users/bolyki/dev/machine/records/nodex/ios27-screens/settings-light.png)
- Server detail uses a single Distribution menu in place of the translucent picker overlay, removing the faint duplicate **Debian** label. Its current selection is exposed as the accessibility value. [Server detail](/Users/bolyki/dev/machine/records/nodex/ios27-screens/server-detail-light.png) · [Distribution menu](/Users/bolyki/dev/machine/records/nodex/ios27-screens/server-detail-menu-light.png)
- tmux Workspace gives the destructive **Kill** button a red tint, distinguishing it from **Interrupt**. [tmux](/Users/bolyki/dev/machine/records/nodex/ios27-screens/tmux-light.png)
- The paywall's gradient button, price strip and full-width trial button make the action area feel heavy beside the system sheet. Soften the gradient and simplify the price strip. [Paywall](/Users/bolyki/dev/machine/records/nodex/ios27-screens/paywall-light.png)

**Fixed:** Server detail Distribution label and tmux **Kill** button tint.

The source review found native SwiftUI tab and navigation bars, and the build emitted no iOS SDK deprecations in the app target.

## Look tidy-ups (19 Nov)

- Onboarding `3ee7af5` uses a system glass-prominent **Get Started** button and a lighter footer. [Light before](/Users/bolyki/dev/machine/records/nodex/ios27-screens/onboarding-light-before.png) · [Light after](/Users/bolyki/dev/machine/records/nodex/ios27-screens/onboarding-light-after.png) · [Dark before](/Users/bolyki/dev/machine/records/nodex/ios27-screens/onboarding-dark-before.png) · [Dark after](/Users/bolyki/dev/machine/records/nodex/ios27-screens/onboarding-dark-after.png)
- Paywall `3bfddc3` uses a flat brand tint for the purchase button and a simpler price row. [Before](/Users/bolyki/dev/machine/records/nodex/ios27-screens/paywall-light-before.png) · [After](/Users/bolyki/dev/machine/records/nodex/ios27-screens/paywall-light-after.png)
- Overview and Settings `d2e7319` show one connection card with **Connect** beside the explanation and place the Settings status on the server row. [Overview before](/Users/bolyki/dev/machine/records/nodex/ios27-screens/server-home-light-before.png) · [Overview after](/Users/bolyki/dev/machine/records/nodex/ios27-screens/server-home-light-after.png) · [Settings before](/Users/bolyki/dev/machine/records/nodex/ios27-screens/settings-light-before.png) · [Settings after](/Users/bolyki/dev/machine/records/nodex/ios27-screens/settings-light-after.png)

## Follow-ups

- The build reported 41 distinct warnings in vendored `swift-nio-ssh`, mainly around sendability and deprecated `fireChannelRead`. Review the vendored dependency before moving it to Swift 6 language mode.
- LogicChecks warned about a redundant `#require` in [BackgroundAlertingPolicyTests.swift](../QA/LogicChecks/Tests/NodexLogicChecksTests/BackgroundAlertingPolicyTests.swift#L529). Simplify the assertion during routine test maintenance.
