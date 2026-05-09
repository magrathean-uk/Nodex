# Dead-code audit — 2026-05-09 (G5)

Audit-only sweep of the Nodex codebase for unused public surface, dead
private declarations, and policy stubs that no longer drive behavior.
**No removals in this iteration** — findings are queued for a separate
considered cleanup PR after human review. The risk of accidentally
removing reflective / dynamic-dispatch / future-API code outweighs the
value of an autonomous-loop deletion.

## Method

1. Enumerate every `public` symbol (type, free function, public method)
   in `Packages/NodexCore/Sources/NodexCore/` (19 files).
2. For each, grep for references across:
   - `Nodex/` (iOS app sources)
   - `Packages/NodexCore/Tests/NodexCoreTests/` (NodexCore tests)
   - `QA/LogicChecks/Tests/NodexLogicChecksTests/` (logic-check tests)
3. Cross-check call chains: a public type whose only consumer is its
   own wrapper (e.g. an error type thrown from one method) is only
   alive if that wrapper itself is alive.
4. Skim app-side `private` / `fileprivate` for file-local dead decls
   (best-effort; SwiftUI runtime dispatch makes this lossy).

## Caveats applied

- `@objc`-marked decls invoked via selectors / KVO / `dynamicCallable`
  intentionally appear unreferenced — not flagged.
- `Codable`, `Equatable`, `Hashable`, `Identifiable` synthesized members
  not flagged.
- SwiftUI `body` and view modifiers are runtime-dispatched — not flagged.
- `Packages/swift-nio-ssh/` is gitignored vendored code (sacred rule 5)
  — out of scope.
- `LocalizedError.errorDescription` overrides may be read by `catch`
  sites that print the localized string, but tracing each catch is
  out of scope; flagged only as Tier 3 caveat.

## Findings

### Tier 1 — Definitely dead (no callers anywhere)

**None.** No fully-orphaned public NodexCore symbols. Every public type,
function, or method has at least one consumer in the app or tests.

This is a strong codebase-health signal: the design overhaul on `main`
at `154a1e2` left no obviously-stranded public API.

### Tier 2 — Probably dead (production code with no behavioral effect)

**`SubscriptionGatePolicy.shouldShowPaywall` and `SubscriptionGateStatus`**
at `Packages/NodexCore/Sources/NodexCore/SubscriptionPolicies.swift:76, 83`.

```swift
public enum SubscriptionGateStatus: Equatable, Sendable {
    case unknown, active, trial, inactive
}

public enum SubscriptionGatePolicy {
    public static func shouldShowPaywall(
        hasCompletedOnboarding: Bool,
        hasServers: Bool,
        isDemoMode: Bool,
        isDevUnlocked: Bool,
        didResolveInitialState: Bool,
        status: SubscriptionGateStatus,
        selectedServerNeedsSetup: Bool
    ) -> Bool {
        false
    }
}
```

The function unconditionally returns `false` regardless of any input.
Every actual paywall presentation in the app routes through
`PremiumGatePolicy.evaluate` and `PremiumFeaturePaywallAction.presentPaywall`
(see `Nodex/UI/Navigation/ContentGate.swift:308-309` plus `DockerView`,
`HistoryView`, `ServicesView` `presentPaywall(_:)` helpers).

The `SubscriptionGatePolicyTests` in LogicChecks (4 tests) verify the
stub returns false in four input combinations — they document the
no-op contract but don't exercise real paywall logic.

Likely a leftover from an earlier paywall design that was migrated to
`PremiumGatePolicy`. `SubscriptionGateStatus` is only used as a
parameter type for this stub, so both go together.

**Recommendation**: deferred. Leave for a separate PR that:
1. Confirms with product/marketing that no future paywall A/B test
   plans to re-activate this gate.
2. Removes the stub + enum + test file as a single atomic deletion.
3. Updates any release notes if the public API reduction is visible.

### Tier 3 — Needs human review

**`ActionAuthorizationError.errorDescription`**
at `Packages/NodexCore/Sources/NodexCore/RedactionAndEntitlementPolicy.swift:82`.

The error itself is alive — `ActionAuthorizationGuard.require(_:)` at
line 72 throws it, and `requireAuthorizedRemoteAction(_:)` wraps the
guard from 7 call sites in the app (`AppViewModel+Services.swift`,
`AppViewModel+Docker.swift`, `AppViewModel+Helpers.swift`).

The `errorDescription` localized string is harder to trace — Swift's
`LocalizedError` conformance is read implicitly when `error.localizedDescription`
is accessed, but the actual catch sites in the app might wrap with
their own UI message instead. Worth confirming the string is read
(not necessarily a removal candidate; possibly a localization correctness
check).

### Notes

- **NodexCore-internal `private` / `fileprivate`**: spot-checked.
  `splitSections`, `init(valueClamped:...)` and other file-private
  helpers all have callers within their own file. No file-private
  dead code surfaced.
- **App-side `private`**: deliberate cursory pass only. SwiftUI
  composition and the `@Observable` macro generate enough indirection
  that systematic per-file scans return false positives. A proper
  app-side dead-code sweep would benefit from `swift-format` or
  `periphery` tooling rather than grep — out of scope here.
- **Earlier-iteration corrections**: an initial grep pass flagged
  `ShortcutCatalogAction` / `ShortcutCatalogPolicy.defaultActions` as
  Tier-2, but cross-check found 2 app callers
  (`AppViewModel+Helpers.swift:289, 585`) plus 1 NodexCore-test caller.
  Symbols are live.

## Why no removals this iteration

Per sacred rule 9 (no destructive operations without approval) and rule
10 (quality > quantity), even a single clean deletion of dead code is
better done as a deliberate human-reviewed change than as part of an
autonomous-loop iteration. The audit's value is the *catalog*; the
delete-or-keep decision is for the user.

The findings here will inform a follow-up cleanup PR scoped to:
1. Decide on `SubscriptionGatePolicy` (remove vs. keep as future
   tripwire).
2. Confirm `ActionAuthorizationError.errorDescription` reachability.

## Tooling recommendation (queued for a future iteration, not this one)

For periodic dead-code checks beyond grep, evaluate:
- **`periphery scan`** — Swift dead-code static analyzer. Could be
  wired as a CI optional check.
- **`swift-format` --recursive --in-place** with `unused-` rules
  enabled — catches some unused-import / unused-decl patterns.

Both would replace ad-hoc grep audits with reproducible tooling. Queue
for when the loop has > 1h of contiguous time — not a 15-min slot fit.
