# BUILD AND RUN

## Requirements

- macOS with an Xcode version that supports the project’s iOS 26.0 deployment target
- iOS 26 simulator runtime installed
- Swift 6 toolchain (already implied by current Xcode for this project)

## Open in Xcode

```bash
open Nodex.xcodeproj
```

Use one of these shared schemes:

- `Nodex Dev` — local/dev workflow, StoreKit config already attached in the scheme
- `Nodex` — standard app scheme

Recommended simulator:

- `iPhone 17 Pro`

## Command-line build

Dev scheme:

```bash
source ../build-env.sh
xcodebuild \
  -project Nodex.xcodeproj \
  -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  build
```

Standard scheme:

```bash
source ../build-env.sh
xcodebuild \
  -project Nodex.xcodeproj \
  -scheme Nodex \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  build
```

## Run

In Xcode:

1. Open `Nodex.xcodeproj`.
2. Select `Nodex Dev` or `Nodex`.
3. Choose `iPhone 17 Pro` simulator.
4. Press Run.

## Logic tests added in this review pass

There is no app-level Xcode test target in the project yet.

Run the added standalone SwiftPM logic tests with:

```bash
source ../build-env.sh
cd QA/LogicChecks
swift test
```

## Optional subscription product override

You can override product IDs for local testing with an environment variable before launch/build:

```bash
export NODEX_SUBSCRIPTION_PRODUCT_IDS='your.subscription.id'
```

The app also supports `NodexSubscriptionProductIDs` in `Info.plist` or `UserDefaults`.

## Suggested smoke test order

1. Onboard server with password auth and connect.
2. Onboard server with SSH key auth and connect.
3. Onboard server with `Later` auth and verify no broken auto-connect loop.
4. Verify first-time host-key trust prompt.
5. Verify host-key mismatch rejection path.
6. Toggle subscription state with the StoreKit config in `Nodex Dev`.
7. Edit selected server host/auth in Settings and confirm reconnect behavior.
8. Test Docker/Podman search, filters, logs, and destructive remove confirmation.
