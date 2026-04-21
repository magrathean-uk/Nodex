# Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH: live metrics, service status, Docker/Podman operations, alerts, and history. It uses no server-side agent.

## Canonical docs

- [Features](./FEATURES.md)
- [How it works](./HOW_IT_WORKS.md)
- [Build and run](./BUILD_AND_RUN.md)
- [Changelog](./CHANGELOG.md)

## Project layout

- `Nodex/App/` - app entry point, view model, polling
- `Nodex/Models/` - persistence, stores, secrets, host-key trust
- `Nodex/Services/SSH/` - SSH client, PTY, parsers, encryption
- `Nodex/Services/Subscription/` - StoreKit purchase and entitlement logic
- `Nodex/UI/` - screens, navigation, onboarding, paywall, components
- `Nodex/Core/` - design system and shared utilities
- `NodexUITests/` - UI test target used by the `Nodex Dev` scheme
- `QA/LogicChecks/` - standalone SwiftPM logic checks

## Build

```bash
source ../build-env.sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
xcodebuild -project Nodex.xcodeproj -scheme Nodex -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

## Tests

```bash
source ../build-env.sh
cd QA/LogicChecks
swift test
```

## Notes

- Keep SSH transport, credential storage, and host-key trust logic isolated from UI.
- Do not treat vendored SSH dependencies or generated package state as source docs.
- Core diagnostics stay available without a subscription. Premium unlocks container controls, remote service actions, and history export.
- Shared schemes are `Nodex Dev` and `Nodex`.
- `Nodex Dev` includes the `NodexUITests` target in the shared scheme.
- Both shared schemes attach `Nodex/App/Resources/Products.storekit`.
- Local subscription override: `NODEX_SUBSCRIPTION_PRODUCT_IDS`.
- SSH trust decisions are reviewable in Settings → Tools → Known Hosts.
- Do not commit secrets, credential file paths, signing material, runtime logs, or local-only overrides.
