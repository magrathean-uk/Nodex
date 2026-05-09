# Force-unwrap audit — 2026-05-09

Comprehensive grep of force-unwrap and crash-trigger patterns across
`Nodex/` and `Packages/NodexCore/Sources/` production sources (tests
and `Packages/swift-nio-ssh/` vendored checkout excluded).

## Inventory

| Pattern                              | Description                          | Production count |
|--------------------------------------|--------------------------------------|------------------|
| `try!`                               | Force-unwrap of throwing call        | **0** (was 2)    |
| `as!`                                | Force-cast                           | 0                |
| `!!`                                 | Stacked force-unwrap                 | 0                |
| `fatalError` / `preconditionFailure` | Explicit unrecoverable crash         | 1                |

## `try!` — eliminated this iteration

Both sites lived in `Packages/NodexCore/Sources/NodexCore/CommandSafety.swift`,
in pure value-type policy logic. Each was safe-by-construction — the
throwing init's invariants were guaranteed by the call site — but `try!`
is a runtime-crash trigger if those invariants ever drift.

Replaced with private `init(unchecked:)` initializers per type. Behavior
is identical; the `try!` is gone, the intent (*"trust me, this is in
range"*) is now explicit at the call site, and the bypass is private so
external callers can't subvert the public validation.

| Site                                                              | Bypass justification                              |
|-------------------------------------------------------------------|---------------------------------------------------|
| `BoundedRemoteInt.clamped(_:min:max:)` (line 46)                  | Value pre-clamped to `[min, max]` via `Swift.min(Swift.max(...))` |
| `TmuxSessionName.defaultName(serverIDPrefix:)` (line 163)          | Name composed from filtered alphanum (≤8) + `"nodex_"` prefix; max len 14, all chars in `allowed`, never starts with `-` |

Coverage added in `Packages/NodexCore/Tests/NodexCoreTests/CommandSafetyClampedTests.swift`:
- 7 tests on `BoundedRemoteInt.clamped` (below/in/above range, both boundaries, `Int.min`/`Int.max`, negative ranges)
- 6 tests on `TmuxSessionName.defaultName` (empty fallback, alphanum, lowercasing, non-alphanum filter, 8-char cap, all-symbols fallback, **public-init round-trip property** — every produced name must re-parse cleanly through the public throwing init)
- 3 sanity tests confirming the public throwing init still rejects bad input (leading dash, spaces, too-long)

## `fatalError` — retained intentionally

`Nodex/Models/Data/DataContainer.swift:47` calls `fatalError` when
SwiftData container init fails on app launch. The persistent store is
unrecoverable from this state — the app cannot proceed. The crash
message is descriptive and survives crash reporting via the system
`os_log` infrastructure. Per AGENTS.md / CLAUDE.md, no third-party
crash reporter is added; relying on Apple's sysdiagnose pathway is
intentional.

## Bare `!` force-unwrap

A targeted regex sweep (`\.[a-zA-Z_][a-zA-Z0-9_]*!`, `\)!`, `\][[:alnum:]_]*!`)
found no production sites. Heuristic-bounded — a static analyzer
(SwiftLint `force_unwrapping`) would maintain the zero count
mechanically. Filed as a follow-up consideration in this doc rather
than queued as its own task.

## Tripwire

The new `CommandSafetyClampedTests` suite fails if either bypass is
ever altered without preserving the safety invariants. Future
iterations could harden further:

```bash
# CI guard (drop in as a fast-checks step):
! grep -rn 'try!' Nodex/ Packages/NodexCore/Sources/ --include='*.swift' || exit 1
```

This single line keeps the count at zero forever.
