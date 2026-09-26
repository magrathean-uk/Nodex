# SSH Command Pipeline

Nodex keeps the direct-SSH trust model: new SSH connections pass a host-key verification gate before authentication completes and command execution begins; commands may reuse a verified connection. No unknown or mismatched host key is accepted silently.

## Pipeline

1. Resolve the selected `HostConfig` into an `SSHServerID` composed of host, port, and username.
2. Reuse an active `SSHActiveConnection` if the root channel is still open; otherwise create one connection task per server identity.
3. Build the authentication delegate through `SSHAuthenticationCoordinator`. Password, key-file, and key-data paths stay separate, and auth failures are tracked as unsupported method or bad credentials.
4. Connect TCP with a 30-second connect timeout and socket keepalive enabled.
5. Install `NIOSSHHandler` with `HostKeyVerifier` before SSH authentication completes.
6. `HostKeyVerifier` checks SwiftData-backed known hosts. Matching keys are marked seen, mismatches report a blocking alert, and unknown keys request explicit user trust.
7. Wait for `UserAuthSuccessEvent` via `SSHAuthCompletionHandler`; map failures through `SSHConnectionErrorMapper` with redacted diagnostics.
8. Run command work through either cached PTY shell runners or `SSHDirectCommandRunner` fallback channels.
9. For status-bearing commands, parse the `__NODEX_STATUS__` marker from direct fallback output.
10. Reset shell runners only for timeout, broken shell, and channel corruption signals. Authentication and parse failures do not retry silently.
11. Disconnect closes shell runners, clears auth trackers, clears in-memory sudo tickets, and closes the root channel.

## Sudo constraints

For non-root users, `executeWithSudo` wraps commands as `sudo -n sh -c '<escaped command>'`. `primeSudoTicket` sends the sudo password as PTY input to `sudo -S -p '' -v`; passwords are not placed in command text, SwiftData, or logs.

## File boundaries

`RealSSHExecutor.swift` owns the public SSH client surface, connection lifecycle, shell session creation, and sudo-ticket flow. Focused runtime helpers own diagnostics, auth coordination, host-key verification, direct command channels, streaming channels, retry/reset policy, key material parsing, and timeout handling.

## Validation

Run the two SwiftPM suites in [CONTRIBUTING.md](../CONTRIBUTING.md) for command and trust policy changes. Exercise unknown-key rejection, explicit trust, mismatch blocking, authentication, reconnect, status markers, and sudo through [the release checklist](../QA/ReleaseSmokeChecklist.md) on an authorized host.
