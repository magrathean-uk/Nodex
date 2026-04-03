# AI.md

## Overview
Nodex is a SwiftUI iOS app for SSH-first Linux server monitoring: metrics, services, alerts, host-key trust, history, and StoreKit gating.

## Layout
- `Nodex/App`: app bootstrapping and access gating.
- `Nodex/Models`: SwiftData entities and domain types.
- `Nodex/Services/SSH`: SSH client, command runners, parsers, host-key handling.
- `Nodex/UI`: onboarding, tabs, screens, components, design system.
- `Packages/`: local package code and tests.
- `HOW_IT_WORKS.md` and `README.md`: runtime behaviour and product summary.

## Commands
```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 16' build
xcodebuild -project Nodex.xcodeproj -scheme Nodex -destination 'platform=iOS Simulator,name=iPhone 16' build
```
The repo documents package tests under `Packages/`, but does not publish one canonical CLI test command for the whole app.

## Guardrails
- Preserve SSH host-key verification and Keychain-backed secret storage.
- Keep telemetry polling and parsing off the main thread.
- Demo mode must not perform live network operations.
