# Repository Guidelines

## Project Structure & Module Organization
The app is an iOS SwiftUI project organized by feature and layer:
- `Nodex/App`: app entry point (`NodexApp.swift`), asset catalogs in `Assets.xcassets`, resources in `Resources/`.
- `Nodex/UI`: SwiftUI screens, navigation, and shared view helpers.
- `Nodex/Models`: data models, stores, and SwiftData persistence/migrations.
- `Nodex/Services`: SSH client/agent work, notifications, subscriptions, and other services.
- `Nodex/Core`: utilities, formatters, design system, and bridging header code.
- `Packages/swift-nio-ssh`: local SwiftPM dependency used by the SSH stack.
- `icons/`: source icon artwork.

## Build, Test, and Development Commands
- `open Nodex.xcodeproj` opens the project in Xcode to run on device/simulator.
- `xcodebuild -project Nodex.xcodeproj -scheme "Nodex" -configuration Debug build` builds the main app.
- `xcodebuild -project Nodex.xcodeproj -scheme "Nodex Dev" -configuration Debug build` builds the dev scheme.
- `xcodebuild -project Nodex.xcodeproj -scheme "Nodex" -destination 'platform=iOS Simulator,name=iPhone 15' test` runs unit tests (if present).

## Coding Style & Naming Conventions
- Use 4-space indentation, keep `// MARK:` sections consistent, and follow Swift API Design Guidelines.
- Types are `UpperCamelCase`, members are `lowerCamelCase`; views typically end with `View` (e.g., `OverviewView`).
- Prefer small, composable SwiftUI views and keep business logic in `Models` or `Services`.

## Testing Guidelines
- The `NodexTests` target exists; add tests under a `NodexTests/` folder with `XCTestCase` classes (e.g., `MetricsStoreTests`).
- Keep tests deterministic; prefer in-memory SwiftData containers when testing persistence.

## Commit & Pull Request Guidelines
- Git history mixes conventional prefixes (`feat:`, `fix:`, `refactor:`) with placeholder `.` messages. Use meaningful, conventional-style subjects.
- PRs should include: a short summary, testing notes (commands run), and screenshots for UI changes. Call out data model or migration changes explicitly.

## Configuration Notes
- StoreKit config lives at `Nodex/App/Resources/Products.storekit`; use it for local IAP testing.
- C crypto sources live under `Nodex/Services/SSH/Encryption/CBcrypt`; avoid editing unless required.
