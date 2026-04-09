# How it works

1. The app connects to a Linux host over SSH.
2. It samples `/proc`, `systemctl`, `journalctl`, and container tooling when available.
3. It parses the results into SwiftData-backed models.
4. The UI renders live metrics, services, alerts, and history.
5. Subscription gating controls which product features are enabled.

## Important implementation notes

- Host key trust is enforced before connecting.
- SSH private keys are encrypted at rest.
- When release or signing docs need credentials, use `~/dev/creds/AuthKey_96SRQR4URV.p8` for the shared ASC key and `~/dev/creds/git.key` for GitHub auth.
- The app is structured as SwiftUI + Observation with strict concurrency in mind.
