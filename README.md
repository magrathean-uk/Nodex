# Nodex (v0.9)

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH, with live metrics, service controls, and alert visibility.

## What You Get

- SSH-first server monitoring with no agent installed on the server.
- Fast system overview for CPU, memory, disk, swap, uptime, and network.
- Service status and service actions (`start`, `stop`, `restart`, `enable`, `disable`).
- Alert view based on journal events plus failed service state.
- Historical metrics storage with CSV export.
- Multi-server management with favorites and quick switching.
- Host key trust/mismatch protection before connecting.
- Optional subscription/paywall flow with StoreKit.

## Tech Stack

- Swift 6
- SwiftUI + Observation
- SwiftData (local persistence)
- StoreKit 2 (subscriptions)
- SwiftNIO + NIOSSH (SSH transport)

## Project Layout

- `Nodex/App` app entry and app-level state orchestration.
- `Nodex/Models` domain models, SwiftData records, and state stores.
- `Nodex/Services/SSH` SSH client, command runner, parsers, and key handling.
- `Nodex/UI` onboarding, tabs, screens, and design system components.
- `Nodex/Services/Subscription` StoreKit purchase and entitlement logic.

## Run Locally

1. Open `Nodex.xcodeproj` in Xcode.
2. Pick scheme `Nodex` or `Nodex Dev`.
3. Build and run on an iOS device or simulator.

Optional CLI build example:

```bash
xcodebuild -project Nodex.xcodeproj -scheme Nodex -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Server Requirements

- Linux host reachable by SSH.
- systemd for full services and journal workflows.
- Core procfs files (`/proc/stat`, `/proc/meminfo`, `/proc/net/dev`, `/proc/diskstats`).
- Tools used when present: `ip`, `df`, `systemctl`, `journalctl`.
- Optional enhanced tooling: `sysstat`, `lm-sensors`, `ethtool`, `nvme-cli`.

## Documentation

- Feature list: `FEATURES.md`
- Architecture and runtime behavior: `HOW_IT_WORKS.md`

