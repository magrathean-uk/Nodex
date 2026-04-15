# Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH: live metrics, service controls, Docker/Podman management, alerts, and history. It uses no server-side agent.

## Canonical docs

- [Features](./FEATURES.md)
- [How it works](./HOW_IT_WORKS.md)
- [Changelog](./CHANGELOG.md)

## Project layout

- `Nodex/App/` - app entry point, view model, polling
- `Nodex/Models/` - SwiftData domain models and stores
- `Nodex/Services/SSH/` - SSH client, PTY, parsers, encryption
- `Nodex/Services/Subscription/` - StoreKit purchase and entitlement logic
- `Nodex/UI/` - screens, navigation, onboarding, paywall, components
- `Nodex/Core/` - design system and shared utilities

## Build

```bash
source ../build-env.sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
xcodebuild -project Nodex.xcodeproj -scheme Nodex -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

## Notes

- Keep the SSH key and host-key handling code isolated from UI.
- Do not treat vendored SSH dependencies or generated package state as source docs.
- App Store Connect signing uses `~/dev/creds/AuthKey_96SRQR4URV.p8`; that key is shared with Termex and Teslatlas.
- GitHub auth notes should reference `~/dev/creds/git.key`.
