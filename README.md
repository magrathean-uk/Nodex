# Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH — live metrics, service controls, alerts, and history. No agent on the server; everything runs over SSH against `/proc`, `systemctl`, and `journalctl`.

## What You Get

- SSH-first server monitoring with no agent installed on the server.
- Fast system overview for CPU, memory, disk, swap, uptime, and network.
- Service status and service actions (`start`, `stop`, `restart`, `enable`, `disable`).
- Docker/Podman container management and monitoring.
- Alert view based on journal events plus failed service state.
- Historical metrics storage with CSV export.
- Multi-server management with favorites and quick switching.
- Host key trust/mismatch protection before connecting.
- **Encrypted SSH private key support** with passphrase handling.
- Optional subscription/paywall flow with StoreKit.

## Tech Stack

- Swift 6 with strict concurrency
- SwiftUI + Observation
- SwiftData (local persistence)
- StoreKit 2 (subscriptions)
- SwiftNIO + NIOSSH (SSH transport, vendored local fork)

## Project Layout

| Path | Role |
|------|------|
| `Nodex/App/` | Entry point (`NodexApp.swift`), core state (`AppViewModel` + extensions) |
| `Nodex/Models/` | Domain types, SwiftData entities, state stores |
| `Nodex/Services/SSH/` | SSH client, PTY runner, parsers, encryption, agent |
| `Nodex/Services/Subscription/` | StoreKit purchase and entitlement logic |
| `Nodex/UI/` | Screens, navigation, onboarding, paywall, shared components |
| `Nodex/Core/` | Design system (`DS` namespace), formatters, build gates, bridging |
| `Packages/swift-nio-ssh/` | Vendored SwiftNIO SSH dependency |

## Build

```bash
# Development build (subscription bypass, demo mode available)
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Production build (subscription gating enabled)
xcodebuild -project Nodex.xcodeproj -scheme Nodex \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

Or open `Nodex.xcodeproj` in Xcode, pick scheme `Nodex` or `Nodex Dev`, and build.

## Server Requirements

- Linux host reachable by SSH.
- systemd for full services and journal workflows.
- Core procfs files (`/proc/stat`, `/proc/meminfo`, `/proc/net/dev`, `/proc/diskstats`).
- Tools used when present: `ip`, `df`, `systemctl`, `journalctl`.
- Optional enhanced tooling: `sysstat`, `lm-sensors`, `ethtool`, `nvme-cli`.

## Documentation

- Feature inventory: `FEATURES.md`
- Architecture and runtime: `HOW_IT_WORKS.md`
- Version history: `CHANGELOG.md`

