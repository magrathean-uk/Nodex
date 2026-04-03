# Nodex Feature List

## Monitoring

- Live overview for CPU load, per-core usage, memory, disk, swap, and uptime.
- Root volume and additional mounted volume usage display.
- Connection quality tracking based on heartbeat latency.
- Optional public IP lookup from the server side.
- Per-interface network rates and totals with default-route detection.
- Network stream mode while the Network tab is active (manual start/stop).
- Loading screen with progress bar and step-by-step sync status on app launch.

## Docker And Container Management

- Docker and Podman container listing with status display.
- Container actions: start, stop, restart, remove.
- Capability detection for Docker/Podman with sudo and socket flags.
- Capability persistence across sessions.
- Cross-shell compatible (works on servers with bash, zsh, or other POSIX shells).

## Services And Operations

- List systemd services with running/failed/stopped classification.
- Filter services (`all`, `running`, `failed`) and search by name/description.
- Service detail with quick actions: start, stop, restart, enable, disable, is-active.
- Process list (top CPU usage) with sort and refresh controls.
- Server power actions from settings (reboot, shutdown, poweroff).

## Alerts And Logs

- Alert generation from recent journal events plus failed service state.
- Severity and category mapping (CPU, memory, disk, network, service, system).
- Alert detail with timeline and raw log payload.
- Service journal viewer (latest lines with pull-to-refresh).
- Optional sudo elevation for journal access when not connected as root.

## Onboarding And Server Management

- Guided onboarding: welcome/demo → connection details → auth setup → optional subscription.
- Authentication modes: password, SSH private key (including encrypted keys with passphrase), or deferred credentials.
- Test connection before finishing onboarding.
- Distro detection and package-manager-aware install hints.
- Multi-server support with favorites and fast switching.
- Auto-connect and active server controls.

## Data And Persistence

- Server configuration persistence via SwiftData.
- Known host fingerprints persisted and rechecked on reconnect; normalized on read.
- Metric history persistence with retention trimming.
- Reliable metrics deletion — clear/reset flows delete SwiftData records and rewrite fallback stores.
- Host deletion cleans up metrics history, keychain entries, and known host records.
- CSV export for history with O(1) memory usage and async file I/O.

## Subscription And Access Control

- StoreKit product loading and purchase flow.
- Entitlement refresh and restore purchases.
- Trial/active/inactive status handling.
- Onboarding/paywall gating for unsubscribed users (except dev unlock or demo mode).

## Security

- SSH host key verification with explicit trust prompt for unknown hosts.
- Host key mismatch detection and warning flow.
- Consistent SHA256 fingerprint normalization across all code paths.
- Encrypted SSH private key support — passphrase entry in onboarding, server settings, and SSH key library. Passphrases stored as separate Keychain companion entries.
- Credential storage in Keychain (with simulator fallback).
- Sudo password caching per session with optional persisted sudo credential.
- Redacted SSH diagnostic logging — no file paths, keychain IDs, or key material in logs.
- SSH key library metadata cleaned on app reset.
- 10 MB SSH output cap prevents memory exhaustion from runaway commands.

