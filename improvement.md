https://github.com/magrathean-uk/Nodex

# Nodex Improvement Plan

## Objective

Make Nodex easier to extend and safer to ship without weakening the direct-SSH trust model or pushing core diagnostics behind premium gates.

## Current State

- Bootstrap is simple and readable. `Nodex/App/NodexApp.swift` wires SwiftData, stores, and root state with low ceremony.
- Root gating is still understandable. `Nodex/UI/Navigation/ContentGate.swift` keeps onboarding and main-shell decisions in one place.
- Security intent is strong. Known-host trust, private-key parsing, and encrypted key handling are first-class concerns.
- Fast logic checks already exist in `QA/LogicChecks/`, which is the right direction for transport and policy-heavy code.
- The main structural risk is `Nodex/Services/SSH/Client/RealSSHExecutor.swift`. It is very large and currently mixes:
  - connection pooling
  - auth offer selection
  - host-key verification
  - command execution
  - shell session setup
  - streaming
  - retry and fallback behavior
  - key parsing
  - error mapping
- The UI shell is also getting heavy. `Nodex/UI/Navigation/RootTabView.swift` is large enough that adding one more global concern will make it brittle.
- Screen files are still manageable, but `OverviewView.swift` and `SettingsView.swift` are already large enough to deserve active containment.
- `Services/Subscription/SubscriptionManager.swift` is a second hotspot. It owns product resolution, bootstrap, purchase, restore, transaction updates, and multiple override sources.
- Test coverage is imbalanced:
  - good on pure logic and policy
  - lighter on SSH transport behavior
  - light on end-to-end UI proof

## What To Keep

- Agentless direct SSH architecture.
- Host-key validation before connect. No silent trust path.
- Safe sudo flow. Secrets must stay off command text.
- Core monitoring available without premium.
- `QA/LogicChecks/` as a fast test surface.
- Settings access to known hosts and key management.

## Key Opportunities

- Shrink the SSH runtime into smaller, testable pieces.
- Reduce singleton-heavy startup behavior and make service boundaries explicit.
- Make premium gates deterministic and easy to fake in tests.
- Keep navigation and shell state from becoming a second app-level monolith.
- Add a real release-proof lane for the flows most likely to regress:
  - onboarding
  - host-key trust
  - connect and reconnect
  - sudo-required actions
  - Docker capability detection
  - premium lockouts

## Priority Hotspots

- `Nodex/Services/SSH/Client/RealSSHExecutor.swift`
- `Nodex/UI/Navigation/RootTabView.swift`
- `Nodex/Services/Subscription/SubscriptionManager.swift`
- `Nodex/UI/Screens/Dashboard/OverviewView.swift`
- `Nodex/UI/Screens/Settings/SettingsView.swift`

## Prioritized Roadmap

### Phase 0: Stabilize the Baseline

- Write a short internal design note for the SSH command pipeline:
  - resolve host
  - validate host key
  - authenticate
  - run command
  - stream output
  - retry or reset
  - disconnect
- Capture one smoke checklist for local proof:
  - first launch
  - add server
  - trust prompt accept
  - trust prompt reject
  - successful connect
  - stale data refresh
  - sudo-required action
  - premium-locked action
- Add tests around current behavior before splitting large files.

### Phase 1: Break Up SSH Core

- Split `RealSSHExecutor.swift` by responsibility. Good extraction targets:
  - `SSHConnectionRegistry`
  - `SSHAuthenticationCoordinator`
  - `HostKeyVerifier`
  - `SSHCommandRunner`
  - `SSHStreamSession`
  - `SSHErrorMapper`
  - `SSHKeyMaterialParser`
- Move mutable connection state behind one owner. An actor-based boundary is a good fit.
- Keep the current public call surface stable during the first refactor pass.
- Add focused tests for:
  - auth fallback order
  - host-key mismatch
  - timeout behavior
  - channel reset after failure
  - sudo ticket priming
  - streaming truncation or bounds

### Phase 2: Simplify Shell and Screen Ownership

- Reduce `RootTabView.swift` into smaller parts:
  - shell container
  - tab graph
  - top-bar and server switcher
  - global prompt and modal coordination
- Keep `ContentGate.swift` thin. Onboarding side effects should move to an onboarding coordinator or use case.
- Split dashboard and settings sections by domain ownership, not only by visible section.
- Avoid turning `AppViewModel` into the next dumping ground while the SSH layer is being cleaned up.

### Phase 3: Make Billing and Gates Boring

- Put StoreKit behind a narrower facade so premium policy can be tested without real StoreKit traffic.
- Separate:
  - product lookup
  - entitlement observation
  - purchase and restore
  - premium feature policy
- Add tests for:
  - unknown vs inactive vs active vs trial
  - dev unlock behavior
  - bootstrap retry behavior
  - onboarding and paywall transitions

### Phase 4: UX and Recovery Improvements

- Make connection-state UX more explicit:
  - connecting
  - reconnecting
  - trust blocked
  - auth failed
  - stale data
  - premium locked
- Tighten first-run explanation around:
  - trust
  - sudo
  - premium boundaries
- Audit settings density so the screen stays operational rather than encyclopedic.
- Make live vs stale vs missing data clearer on the dashboard.

### Phase 5: Release and Hardening

- Add bounded diagnostics and redaction checks for SSH-related logs and surfaced errors.
- Re-check deployment target and release metadata policy in `Nodex.xcodeproj` so support policy is intentional.
- Define one repeatable local release-proof lane:
  - app build
  - logic checks
  - trust/connect smoke
  - StoreKit sanity
  - screenshot refresh if store assets changed

## Guardrails

- Do not weaken host-key enforcement.
- Do not move passwords, sudo secrets, or key material into SwiftData or logs.
- Do not inline sudo passwords into command text.
- Do not let premium-gated features break core monitoring.
- Do not edit vendored or derived dependency output unless the task explicitly targets it.
- Keep refactors behavior-preserving until tests prove parity.

## Acceptance Signals

- `RealSSHExecutor.swift` is no longer the dominant transport dumping ground.
- Host-key, auth, command, and streaming behavior each have focused tests.
- Root navigation is split enough that adding one screen does not require editing a giant shell file.
- Premium policy can be verified without real StoreKit calls.
- A smoke path exists for onboarding, trust prompt, connect, locked feature, and refresh.
- Release proof is documented and repeatable.

## Good First Slices

- Extract SSH error mapping and auth tracking out of `RealSSHExecutor.swift`.
- Add a fakeable billing facade and move premium policy tests beside it.
- Split `RootTabView.swift` into shell plus top-bar and server-switcher components.
- Add one UI smoke flow for host-key trust and one for a premium-locked remote action.

## Output Required At End

- A full zip containing the updated source code, this improvement plan, and all implementation changes.
