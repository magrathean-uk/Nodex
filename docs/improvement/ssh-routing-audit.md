# SSH command-routing audit (A4) — 2026-05-09

How `RealSSHExecutor` decides between the **shell-pipeline** transport
(cached PTY runner per `(host, channel)`) and the **direct-channel**
transport (fresh `SSH_MSG_CHANNEL_OPEN` per command via
`runDirectCommand`).

## Decision tree

The decision is **caller-driven** through `RemoteCommandPlan.transport`,
which is a pure NodexCore value type:

```swift
public enum RemoteCommandTransport: Equatable, Sendable {
    case shell(channel: RemoteCommandChannel)
    case direct
}
```

`RealSSHExecutor.execute(on:plan:sudoPassword:)`
(`Nodex/Services/SSH/Client/RealSSHExecutor.swift:168–200`) dispatches:

| `plan.transport`       | Executor entry point                              | Channel lifecycle                                                |
|------------------------|---------------------------------------------------|------------------------------------------------------------------|
| `.shell(channel: ch)`  | `execute(on:rawCommand:timeout:channel:)` line 101 | Cached `PTYCommandRunner` per (host, ch); reused across commands |
| `.direct`              | `executeDirect(on:rawCommand:timeout:)` line 210   | Fresh `SSH_MSG_CHANNEL_OPEN` per command                          |

Sudo escalation (`plan.privilege == .sudo`) is layered on top — the
sudo session is primed once via `primeSudoTicket` and the same
transport choice is honored.

## Per-feature transport selection

Callers choose by feature shape:

- **Parsed-output commands** (journalctl JSON, structured `ps`,
  `systemctl show`): use `.shell(channel: …)` so the cached PTY
  preserves shell state across calls (e.g. heredoc-fed scripts,
  multi-step pipelines, env vars carried between probes).
- **Status-only / one-shot commands** (`uname -a`, `cat /proc/loadavg`,
  health checks, the connection smoke test in tests): use `.direct`.
  No state needed; lower overhead per call once a connection exists.

The `RemoteCommandChannel` enum (`.fast`, `.ops`, `.logs`) lets the
shell-pipeline path multiplex per-feature work across **separate** PTY
runners on the **same** SSH connection. Each channel has its own
runner cache key in `RealSSHExecutor.shellRunners[serverID][channel]`,
so a slow `journalctl` on `.logs` doesn't block a fast `loadavg` poll
on `.fast`.

## Implicit fallback path

`execute(...)` (shell-pipeline) has one runtime decision:

```swift
// RealSSHExecutor.swift:130–152 (excerpt)
if SSHRuntimePolicy.shouldFallback(for: error) {
    await resetRunner(for: server, channel: channel)
    let connection = try await resolveConnection(for: server)
    let output = try await runDirectCommand(rawCommand, using: connection, timeout: timeout)
    // …
}
```

When the cached PTY runner reports a broken-shell signal — `printf`
marker missing, `exit -1` rc capture failed, `__nodex` marker missing,
shell-session-closed — the executor:

1. Tears down the runner via `resetRunner(for:channel:)`
2. Re-resolves the connection (cached or fresh)
3. Retries the same command via direct-channel

This fallback is **gated by pure logic** in NodexCore:
`SSHRuntimePolicyLogic.shouldFallback(for:)`. Sacred rule 1
(docs/SSH_COMMAND_PIPELINE.md:16) constrains the fallback set:
**auth and parse failures NEVER trigger fallback**. The reset gate is
similarly constrained — see A5 commit `7d81cc1` for the regression
guards.

`executeDirect(...)` does NOT fall back to anything; it surfaces the
error to the caller. This is intentional — direct calls are typically
status probes where retry semantics belong to the caller (e.g.
`executeDirectWithRetry` for the smoke-test path).

## Coverage status

Pure-logic test coverage now exists at three layers:

1. **Routing decisions** (this iteration, A4): 5 new `@Test` methods in
   `NodexCorePolicyTests` covering `direct()` factory, channel
   variants, direct+sudo, `requiringSudo()` value-preservation, and
   structural equality.
2. **Fallback eligibility** (A5, commit `7d81cc1`): the
   `runnerResetSacredRuleAuthAndParseNeverReset` test family in
   `SSHRuntimePolicyLogicTests` locks in `shouldFallback` /
   `shouldResetRunner` semantics across all error categories.
3. **Sudo wrap correctness** (E7, commit `2986a85`): property tests
   covering the `sudo -n sh -c '<escaped>'` wrap that BOTH transports
   route through when `privilege == .sudo`.

The transport-choice surface is therefore covered by pure tests
without needing to exercise the actor-isolated `RealSSHExecutor`
itself.

## Findings & recommendations

✓ **Routing is caller-driven and explicit.** No hidden heuristics
  about "should this command go direct?". Every feature names its
  transport in the plan it constructs.

✓ **Fallback is conservative and policy-gated.** A broken shell can
  never leak auth or parse failures into the direct path; sacred-rule
  guards block that.

✓ **Channel multiplexing exists.** Polling can fan out across
  `.fast` / `.ops` / `.logs` independently.

→ **Future polish (Phase A2):** the executor today serializes
  per-channel commands (one runner = one in-flight command at a
  time). For the high-fan-out polling burst, parallel channels are
  the win. A2's audit and fanout work would slot in here — no
  routing changes needed, just call-site parallelism.

→ **No action required this iteration.** The routing surface is
  small, explicit, and now fully tested.
