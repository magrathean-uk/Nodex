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

The later capture used revision `e82a2ae` and a separate iPhone 17 Pro on iOS 27.2. Four temporary UI tests passed using demo mode and the Dev scheme's local US StoreKit fixture. The simulator was shut down and deleted; no live SSH tests ran. UI test result (local capture `ios27-ui-captures.xcresult`, not kept in the repo)

A 19 November follow-up rebuilt `Nodex Dev` and passed the server-detail and tmux capture tests on an iPhone 17 Pro running iOS 27.2. Selecting Fedora changed the Distribution row and its accessibility value from Debian to Fedora. LogicChecks passed all 308 tests, and the disposable simulator was shut down and deleted. UI test result (local capture `ios27-ui-fixes.xcresult`, not kept in the repo)

- Onboarding fitted in both appearances. The solid blue **Get Started** button and full-width footer look heavy next to Liquid Glass. Try the system glass-prominent button style and a lighter footer tint. Light (local capture `ios27-screens/onboarding-light.png`, not kept in the repo) · Dark (local capture `ios27-screens/onboarding-dark.png`, not kept in the repo)
- Overview's floating tab bar and toolbar rendered cleanly. The offline pill and two status cards repeat the same state. Combine the status cards and keep **Connect** beside the explanation. Overview (local capture `ios27-screens/server-home-light.png`, not kept in the repo)
- Settings repeats the server name and connection state in the status card and server list. Fold the status into the server row to make the page less crowded. Settings (local capture `ios27-screens/settings-light.png`, not kept in the repo)
- Server detail uses a single Distribution menu in place of the translucent picker overlay, removing the faint duplicate **Debian** label. Its current selection is exposed as the accessibility value. Server detail (local capture `ios27-screens/server-detail-light.png`, not kept in the repo) · Distribution menu (local capture `ios27-screens/server-detail-menu-light.png`, not kept in the repo)
- tmux Workspace gives the destructive **Kill** button a red tint, distinguishing it from **Interrupt**. tmux (local capture `ios27-screens/tmux-light.png`, not kept in the repo)
- The paywall's gradient button, price strip and full-width trial button make the action area feel heavy beside the system sheet. Soften the gradient and simplify the price strip. Paywall (local capture `ios27-screens/paywall-light.png`, not kept in the repo)

**Fixed:** Server detail Distribution label and tmux **Kill** button tint.

The source review found native SwiftUI tab and navigation bars, and the build emitted no iOS SDK deprecations in the app target.

## Look tidy-ups (19 Nov)

- Onboarding `3ee7af5` uses a system glass-prominent **Get Started** button and a lighter footer. Light before (local capture `ios27-screens/onboarding-light-before.png`, not kept in the repo) · Light after (local capture `ios27-screens/onboarding-light-after.png`, not kept in the repo) · Dark before (local capture `ios27-screens/onboarding-dark-before.png`, not kept in the repo) · Dark after (local capture `ios27-screens/onboarding-dark-after.png`, not kept in the repo)
- Paywall `3bfddc3` uses a flat brand tint for the purchase button and a simpler price row. Before (local capture `ios27-screens/paywall-light-before.png`, not kept in the repo) · After (local capture `ios27-screens/paywall-light-after.png`, not kept in the repo)
- Overview and Settings `d2e7319` show one connection card with **Connect** beside the explanation and place the Settings status on the server row. Overview before (local capture `ios27-screens/server-home-light-before.png`, not kept in the repo) · Overview after (local capture `ios27-screens/server-home-light-after.png`, not kept in the repo) · Settings before (local capture `ios27-screens/settings-light-before.png`, not kept in the repo) · Settings after (local capture `ios27-screens/settings-light-after.png`, not kept in the repo)

## Native design pass (16 Dec 2026, ships as 2027.1.0)

Branch `design-ios27` moves the whole interface onto system components, following the iOS 26/27 Human Interface Guidelines. It changes no features or behaviour.

- **Screens** are inset grouped `List`s: `Card` is a `Section` with a system header and footer, `CardRow` is `LabeledContent` with a `Label`, and the hand-drawn card, divider, header, chip and stroke styles are gone. Titles and subtitles live in the navigation bar, and toolbar items are grouped by the system.
- **Controls**: main actions use `.glassProminent`/`.glass`, row actions are list buttons or `.bordered`/`.borderless`, and filters use the segmented `Picker`. The poll interval uses `Stepper`, appearance and distribution use menu `Picker`s, settings switches are `Toggle` rows, expanders are `DisclosureGroup`s, progress is `ProgressView`/`Gauge`, and charts use Swift Charts.
- **Search** in Services, Docker and Alerts uses `.searchable` in the navigation bar drawer.
- **Sheets** use `Button(role: .close/.cancel/.confirm)` in the toolbar. The sudo prompt and host-key prompt are `Form`/`List` sheets.
- **Empty and blocking states** use `ContentUnavailableView`, including App Lock and the store-unavailable screen.
- **Colours and type**: system grouped backgrounds, label and separator colours, system green/orange/red, and Dynamic Type text styles. Only the brand accent stays an asset, and fifteen unused colour sets were removed.

Custom looks kept, each because no system component covers it:

- The launch sync overlay (app icon, progress and step list). It is a full-screen connection splash built from system controls.
- `AppIconView` masks the bundle icon to the icon shape, since the app icon has no SwiftUI view.
- The onboarding toolbar back button. The steps are state-driven so the draft survives moving between them, and the button is an icon-only system toolbar item.
- Status words (`Chip`) are tinted `Label`s, because iOS has no tag component.
- The Fleet Board three-up averages and the interface traffic row are row layouts using system text styles.
- Window paging (**Older**, **Latest**, **Newer**) keeps three `.bordered` buttons in one row.

Tests: `NodexCore` 169, `LogicChecks` 439 and `SSHRuntimeChecks` 49 passed. Four source-shape checks were updated for the new structure. `NodexUITests` passed on iOS 27.2 simulators. The demo tests ran on an iPhone 17 Pro, the screenshot tour on an iPhone 17 Pro Max and an iPad Pro 13-inch, and the live-SSH tests were skipped. The test helpers now handle list collection views and the search field in the navigation bar. App Store screenshots for 2027.1.0 are in [artifacts/appstore-screens-2027.1.0](../artifacts/appstore-screens-2027.1.0).

## Follow-ups

- The build reported 41 distinct warnings in vendored `swift-nio-ssh`, mainly around sendability and deprecated `fireChannelRead`. Review the vendored dependency before moving it to Swift 6 language mode.
- LogicChecks warned about a redundant `#require` in [BackgroundAlertingPolicyTests.swift](../QA/LogicChecks/Tests/NodexLogicChecksTests/BackgroundAlertingPolicyTests.swift#L529). Simplify the assertion during routine test maintenance.
