# Changelog

Nodex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept
with the release metadata, not here.

## 2027.1.0 (build 5), unreleased

- Settings > Crash reports keeps the last 20 crash, hang and abnormal-exit reports that iOS hands Nodex
  (MetricKit), with host names, user names, file paths and tokens removed. Send diagnostics mails them to
  support or opens the share sheet; nothing leaves the device otherwise. Clear deletes them.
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
