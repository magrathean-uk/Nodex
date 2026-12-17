# Changelog

Nodex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept
with the release metadata, not here.

## 2027.1.0 (build 5), unreleased

- Crash reports go to Magrathean's own crash server (sentry-cocoa sending to a self-hosted GlitchTip) with
  no user, install or device identifier and no IP address. Settings > Share anonymous usage and crash data,
  on by default, turns it off and deletes anything not yet sent; a remote switch can stop all uploads.
  Anonymous usage counts (opens per day, screens, service actions by kind, setup size in buckets, connection errors) go to Magrathean's own statistics server (Umami), never hostnames, addresses, users or service names.
- Redesigned for iOS 27. Every screen uses native inset grouped lists, navigation-bar titles and toolbars,
  system glass and bordered buttons, segmented and menu pickers, toggles, steppers and disclosure rows,
  navigation-bar search, system sheets, empty states, gauges and Swift Charts.
- Colours and type follow the system: semantic colours and Dynamic Type text styles, keeping only the brand
  accent.
- Server and service details open through value-based navigation, so each detail is built only when it is
  opened.
- New App Store screenshots for iPhone 6.9-inch and iPad 13-inch are in `artifacts/appstore-screens-2027.1.0`.
- No feature or behaviour changes. Details, and the custom looks kept, are in `docs/ios27-check.md`.

## 2026.12.0 (build 4)

- Moved to calendar versioning, with no app changes from 6.1.2.
