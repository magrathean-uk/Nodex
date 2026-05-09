# Concurrent command-fanout audit (A2) — 2026-05-09

## Posture

The polling architecture already runs concurrently at three layers.
No concrete sequential anti-pattern was found in the surveyed paths.
The C5 + C1 work (commits `9925b04`, `9438c5d`) made the SwiftData
side cheap enough that any remaining latency is dominated by SSH
round-trip time, not local computation.

## Concurrency layers (top-down)

### 1. Per-feature parallelism

`Nodex/App/FeaturePollScheduler.swift:113` — `start(feature:)`
spawns an independent `Task { while !Task.isCancelled { ... } }` for
each `ServerMonitorFeature`:

```swift
tasks[feature] = Task { [weak self] in
    while !Task.isCancelled, canContinue() {
        await self.runPoll(feature: feature, poll: poll)
        try? await Task.sleep(nanoseconds: ...)
    }
}
```

Features (`overview`, `services`, `network`, `docker`, etc.) run
**concurrently** — each has its own scheduling loop, with no
central serialization. A slow `services` poll cannot block a `fast`
poll.

### 2. Per-channel multiplexing on the SSH connection

`RealSSHExecutor.shellRunners[serverID][channel]` caches a separate
`PTYCommandRunner` per `(host, channel)` tuple. The three channels
(`.fast`, `.ops`, `.logs`) get **independent PTY sessions over the
same SSH connection**. So `fastPoll` on `.fast` doesn't block
`slowPoll` on `.ops`.

The connection itself is reused across channels (see C5/C1 audit
commits) — channel multiplexing is a NIOSSH primitive (one
`SSH_MSG_CHANNEL_OPEN` per `.fast`/`.ops`/`.logs`).

### 3. Per-call ad-hoc parallelism

Where a single feature needs multiple unrelated commands at startup,
the code uses fire-and-forget `Task { }` to issue them in parallel.
Example from `AppViewModel+Connection.swift:171-178`
(`primeConnection`):

```swift
Task {
    _ = try? await self.sshClient.execute(on: config, ..., channel: .fast)
}
Task {
    _ = try? await self.sshClient.execute(on: config, ..., channel: .ops)
}
```

Pre-warms both channels in parallel without awaiting the warmup
results.

## What was checked

- 30+ `sshClient.execute` / `executeDirect` / `executeWithStatus`
  call sites across `AppViewModel+*`, `Stores.swift`, `MonitoringService`.
- `FeaturePollScheduler.start` and `runPoll`.
- `PollingService` — confirmed it owns scheduling cadence (jitter,
  freshness, slow-poll gating), not command sequencing. Each feature's
  poll closure is opaque to the scheduler.

## Findings

No call site was found running multiple SSH commands in a serial
`await; await; await` chain when those commands could trivially be
fanned out. The existing patterns are:

- **Single-shot per call** (most polls) — one command, one channel,
  parsing on the local side. Already optimal.
- **Sequential by causal dependency** — e.g. capabilities discovery
  reads `os-release` before deciding the next probe. Cannot
  parallelize without re-architecting the discovery flow.
- **Already-parallel via Task** — see `primeConnection` above.

## Aim from loop spec — reassessment

The original A2 brief targeted "1.5×–3× speedup without exceeding 4
concurrent channels per host". On inspection, that win is **already
in the architecture**:
- Per-feature parallelism delivers concurrency across the 4 polling
  workloads (fast, slow, services, docker).
- Per-channel multiplexing keeps total active channels ≤ 3 at steady
  state (`.fast`, `.ops`, `.logs`).
- Per-feature scheduling means the worst case is 4 channels open
  simultaneously (one per active feature), well under the 4-channel
  budget.

A naive `await execute(...) ; await execute(...)` is precisely the
anti-pattern the loop wanted to find — and it doesn't exist in the
surveyed code.

## Future hardening (optional)

If a future feature wants to issue **multiple unrelated commands in
parallel within one poll closure**, the idiomatic pattern is:

```swift
async let cpu = sshClient.execute(on: host, plan: cpuPlan)
async let mem = sshClient.execute(on: host, plan: memPlan)
async let disk = sshClient.execute(on: host, plan: diskPlan)
return try await Stats(cpu: cpu, memory: mem, disk: disk)
```

`async let` provides task-group-style parallelism with structured
concurrency. Use this whenever a poll needs ≥ 2 commands that can
race.

## Recommendation

**No code change.** The architecture is already concurrent at every
layer that matters. A regression test is unwarranted because the
patterns are scheduler-driven rather than predicate-driven (a
source-scan would not catch the kind of "added a serial await chain
inside a poll closure" anti-pattern the audit warned against).

Future audits can re-run this survey — the grep for
`sshClient.execute` followed by another `await sshClient.execute` in
the same function body is mechanically scriptable; consider adding it
to a future iteration if the codebase grows into a more complex
polling shape.
