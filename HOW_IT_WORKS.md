# How it works

1. The app connects to a Linux host over SSH.
2. It samples `/proc`, `systemctl`, `journalctl`, and container tooling when available.
3. It parses the results into SwiftData-backed models plus local security stores.
4. The UI renders live metrics, services, alerts, history, and explicit stale-data state.
5. Subscription checks run in the background; core diagnostics remain available while premium gates specific control features.

## Important implementation notes

- Host key trust is enforced before connecting.
- Host key trust decisions are recorded locally and can be reviewed from Settings → Tools → Known Hosts.
- SSH private keys are encrypted at rest.
- The app is structured as SwiftUI + Observation with strict concurrency in mind.
- Do not document or commit local credential paths, signing material, or other secret-bearing setup details.
