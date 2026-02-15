# Nodex Feature List (v0.9)

## Monitoring

- Live overview for CPU load, per-core usage, memory, disk, swap, and uptime.
- Root volume and additional mounted volume usage display.
- Connection quality tracking based on heartbeat latency.
- Optional public IP lookup from the server side.
- Per-interface network rates and totals with default-route detection.
- Network stream mode while the Network tab is active.

## Services And Operations

- List systemd services with running/failed/stopped classification.
- Filter services (`all`, `running`, `failed`) and search by name/description.
- Service detail with quick actions:
- `systemctl start`
- `systemctl stop`
- `systemctl restart`
- `systemctl enable`
- `systemctl disable`
- `systemctl is-active`
- Process list (top CPU usage) with sort and refresh controls.
- Server power actions from settings (`reboot`, `shutdown`, `poweroff`).

## Alerts And Logs

- Alert generation from recent journal events plus failed service state.
- Severity and category mapping (CPU, memory, disk, network, service, system).
- Alert detail with timeline and raw log payload.
- Service journal viewer (latest lines with pull-to-refresh).
- Optional sudo elevation for journal access when not connected as root.

## Onboarding And Server Management

- Guided onboarding:
- Welcome/demo step
- Connection details
- Authentication setup
- Optional subscription step
- Authentication modes:
- Password (stored in Keychain)
- SSH private key data (stored in Keychain)
- Credentials later/no auth mode
- Test connection before finishing onboarding.
- Distro detection and package-manager-aware install hints.
- Multi-server support with favorites and fast switching.
- Auto-connect and active server controls.

## Data And Persistence

- Server configuration persistence via SwiftData.
- Known host fingerprints persisted and rechecked on reconnect.
- Metric history persistence with retention trimming.
- Legacy UserDefaults to SwiftData migration path.
- CSV export for history.

## Subscription And Access Control

- StoreKit product loading and purchase flow.
- Entitlement refresh and restore purchases.
- Trial/active/inactive status handling.
- Onboarding/paywall gating for unsubscribed users (except dev unlock or demo mode).

## Security

- SSH host key verification with explicit trust prompt for unknown hosts.
- Host key mismatch detection and warning flow.
- Credential storage in Keychain (with simulator fallback).
- Sudo password caching per session with optional persisted sudo credential.

