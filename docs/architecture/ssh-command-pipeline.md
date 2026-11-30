# SSH Command Pipeline

Nodex keeps the direct-SSH trust model: new SSH connections pass a host-key verification gate before authentication completes and command execution begins; commands may reuse a verified connection. No unknown or mismatched host key is accepted silently.

## Pipeline

1. Resolve the selected `HostConfig` into an `SSHServerID` composed of host, port, and username.
2. Reuse an active `SSHActiveConnection` if the root channel is still open; otherwise create one connection task per server identity.
3. Build the authentication delegate through `SSHAuthenticationCoordinator`. Password, key-file, and key-data paths stay separate, and auth failures are tracked as unsupported method or bad credentials.
4. Connect TCP with a 30-second connect timeout and socket keepalive enabled.
5. Install `NIOSSHHandler` with `HostKeyVerifier` before SSH authentication completes.
6. `HostKeyVerifier` checks SwiftData-backed known hosts. Matching keys are marked seen, mismatches report a blocking alert, and unknown keys request explicit user trust.
7. Wait for `UserAuthSuccessEvent` via the `SSHAuthCompletionHandler` of the connection attempt that won NIO's Happy Eyeballs race (each attempt has its own, kept by `SSHAuthPromiseBox`); map failures through `SSHConnectionErrorMapper` with redacted diagnostics.
8. Run command work through either cached PTY shell runners or `SSHDirectCommandRunner` fallback channels. Only a read-only `RemoteCommandPlan` (`isReadOnly`, false by default) is sent again on a direct channel when the shell loses it (timeout, closed shell session, unreadable status). A mutating or privileged command is never re-sent: it ends with `RemoteCommandOutcomeUnknown`, which the UI shows as "Outcome unknown". Privileged means any plan run through `SudoSession` (sudo privilege, also for a root login) and any read with sudo in its command text (root journal, service-log, service-detail and log-explorer reads are not read-only); capability discovery (tmux probe) and the support bundle (remote archive) change the server and are not read-only either (D46). When the shell closes, only the command in flight has an unknown outcome; commands still queued in the runner fail with "Not sent" (a read-only one may use the direct channel). Reboot, Shutdown and Power Off show "initiated" when the command returned or the connection dropped after the runner confirmed its write; a rejected sudo password, an unsent command, a timed-out answer, a close before the write was confirmed or a shell Nodex reset itself is an error (D48). The policy (`SSHRuntimePolicyLogic.mayResend`) refuses a re-send for any command with sudo in its text or with input, on every route (shell execute, `executeWithStatus`, plans and raw commands), so the sudo ticket probe never falls back; `executeWithStatus` makes at most one direct attempt (D48).
9. For status-bearing commands, parse the `__NODEX_STATUS__` marker from direct fallback output.
10. Reset shell runners only for timeout, broken shell, and channel corruption signals. Authentication and parse failures do not retry silently.
11. Disconnect closes shell runners, clears auth trackers, clears in-memory sudo tickets, and closes the root channel.

## Sudo constraints

For non-root users, `executeWithSudo` wraps commands as `sudo -n sh -c '<escaped command>'`. `primeSudoTicket` sends the sudo password as one line of PTY input; `head -n 1` reads it and pipes it to `sudo -S -p '' -v`, so sudo gets end of input and stops after one try, and the password is never an argument of any process or held in a shell variable. Terminal echo is off while it is read (tty settings saved and restored), and the PTY runner strips the input from every captured output regardless. Only the `-v` result is classified (wrong password, missing sudo, account outside sudoers: `SSHRuntimePolicyLogic.classifySudoFailure`); a refused `sudo -n true` probe goes on to the password step unless sudo is missing. A session-cached password sudo rejects as wrong is dropped (`SudoSessionCache.prime`); passwords are not placed in command text, SwiftData, or logs.

The services command sets SYSTEMD_COLORS=0 because some systemd versions emit ANSI-coloured JSON in an interactive PTY. Network commands use `ip -color=never` for the same reason. The PTY runner also strips Bash bracketed-paste framing from completed command output. Parsers must receive plain text. Sudo ticket priming and single-line privileged actions use a single shell input line so sudo cannot consume the following status-marker lines; for ticket priming, the next line carries the password.

## File boundaries

`RealSSHExecutor.swift` owns the public SSH client surface, connection lifecycle, shell session creation, and sudo-ticket flow. Focused runtime helpers own diagnostics, auth coordination, host-key verification, direct command channels, streaming channels, retry/reset policy, key material parsing, and timeout handling.

## Validation

Run the two SwiftPM suites in [CONTRIBUTING.md](../../.github/CONTRIBUTING.md) for command and trust policy changes. Exercise unknown-key rejection, explicit trust, mismatch blocking, authentication, reconnect, status markers, and sudo through [the release checklist](../../QA/ReleaseSmokeChecklist.md) on authorized, isolated hosts. The opt-in `NodexUITests` live configuration accepts `NODEX_UI_TEST_LIVE_HOST`, `_USERNAME`, `_NAME`, `_PORT`, and `NODEX_UI_TEST_KEY_TEXT` for key onboarding. `NODEX_UI_TEST_KEY_PATH` also works when the UI test runner can read that path; a host-only path on the Mac is not available inside an iOS simulator. Add `NODEX_UI_TEST_LIVE_PASSWORD` for password authentication and `NODEX_UI_TEST_LIVE_SUDO_SERVICE` for a disposable systemd restart test; `NODEX_UI_TEST_LIVE_SUDO_PASSWORD` covers valid password-protected sudo, `NODEX_UI_TEST_LIVE_USE_SAVED_SUDO=1` tests the saved-credential route, and `NODEX_UI_TEST_LIVE_REQUIRE_SUDO_PASSWORD=1` enables the wrong-password regression on that fixture. Keep these values and any patched `.xctestrun` file outside Git. Compare the guest unit's `InvocationID` before and after each UI restart to prove the command took effect.
