# Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH. It stays agentless: metrics, services, alerts, history, and container status all come from the target host over SSH.

Built by [Magrathean UK](https://magrathean.uk).

## Canonical docs

- [Agent guide](./AGENTS.md)
- [Architecture](./ARCHITECTURE.md)

## Repo map

- `Nodex/App/` - app entry, scenes, assets, StoreKit config
- `Nodex/Core/` - shared utilities and design system
- `Nodex/Models/` - persisted models and local stores
- `Nodex/Services/SSH/` - SSH transport, PTY, parsers
- `Nodex/Services/Subscription/` - StoreKit entitlement logic
- `Nodex/UI/` - onboarding, server screens, settings, navigation
- `NodexUITests/` - UI flow coverage for the `Nodex Dev` scheme
- `QA/LogicChecks/` - SwiftPM logic checks
- `Packages/swift-nio-ssh/` - vendored SSH dependency

## Local build

```bash
source ../build-env.sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
xcodebuild -project Nodex.xcodeproj -scheme Nodex -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
cd QA/LogicChecks && swift test
```

## Notes

- Shared schemes are `Nodex Dev` and `Nodex`.
- Both shared schemes point at `Nodex/App/Resources/Products.storekit`.
- `NODEX_SUBSCRIPTION_PRODUCT_IDS` overrides local StoreKit product IDs.
- Core diagnostics stay outside the paywall. Premium unlocks container controls, remote actions, and history export.
- Known host trust decisions stay visible in Settings -> Tools -> Known Hosts.

