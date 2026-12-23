# Changelog

Nodex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept
with the release metadata, not here.

## 2027.1.0 (build 7), 20 December 2026

- Build 7 replaces approved build 6 and adds two things: Services counts and filters only units with a live
  process as running, so a finished one-shot (systemd `active (exited)`) shows as Exited instead of Running;
  and the listing gains an iPhone app preview video (`marketing/app-store/previews/en-GB/iphone`).

- Crash reports go to Magrathean's own crash server (sentry-cocoa sending to a self-hosted GlitchTip) with
  no user, install or device identifier and no IP address. Crash reports and usage counts are always on and
  anonymous; there is no setting for them, and only Magrathean's remote switch can stop all uploads.
  Anonymous usage counts go to Magrathean's own statistics server (Umami), never hostnames, addresses, users
  or service names. `.github/SECURITY.md` lists everything that is sent.
- Redesigned for iOS 27. Every screen uses native inset grouped lists, navigation-bar titles and toolbars,
  system glass and bordered buttons, segmented and menu pickers, toggles, steppers and disclosure rows,
  navigation-bar search, system sheets, empty states, gauges and Swift Charts.
- Colours and type follow the system: semantic colours and Dynamic Type text styles, keeping only the brand
  accent.
- Server and service details open through value-based navigation, so each detail is built only when it is
  opened.
- New App Store screenshots for iPhone 6.9-inch and iPad 13-inch are in `artifacts/appstore-screens-2027.1.0`.
- Build 6 adds the December 2026 review fixes (#26, #32 to #64): Overview leads with current readings,
  fleet coverage and urgent exceptions; missing or cached readings are never shown as zero; History keeps
  spikes and gaps, copes with sparse data and confirms CSV exports; setup, host-key confirmation and
  reconnect share one flow; Settings separates global and per-server options and groups its tools; widgets
  cover unchecked servers and reload less; routine refreshes do less work; and the unused process list,
  disk chart and forwarding Settings stubs are retired. iOS 27 design details, and the custom looks kept,
  are in `docs/ios27-check.md`.

## 2026.12.0 (build 4)

- Moved to calendar versioning.
- SSH connections prefer a hybrid post-quantum key exchange (ML-KEM-768 with X25519) when the server supports
  it, and a failed key exchange closes the connection.
- Background checks no longer clear a service alert because a long service name was shortened or the service
  list had not loaded.
- Service output stays readable when Fedora's shell adds its own control sequences.
