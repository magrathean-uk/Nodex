# SSH agent-forwarding audit (E5) — 2026-05-09

## Posture

**Agent forwarding is dormant by default.** The strongest possible
security state: agent identities cannot leak from the user's device
to a remote server because the agent-forwarding channel handler is
never installed in the NIO pipeline.

## Inventory

| Component                                                          | State                                                             |
|--------------------------------------------------------------------|-------------------------------------------------------------------|
| `Nodex/Services/SSH/Agent/AgentServerHandler.swift` (393 lines)    | Fully implemented; **zero callers** anywhere in production sources |
| `Nodex/Services/SSH/Agent/AgentProtocol.swift` (118 lines)         | Defines `AgentIdentityProvider`; **zero conforming types** in production |
| `SSHConfiguration.forwardAgent: Bool = false`                       | Plumbed through the configuration init; **never read** anywhere   |
| Any `pipeline.addHandler(AgentServerHandler(...))`                  | Zero matches across `Nodex/` and `Packages/NodexCore/Sources/`    |

The wire-protocol implementation is sound (session-bind verification,
SSH-agent message types, signature parsing for ed25519 / ECDSA P-256/384/521 /
RSA SHA-1/256/512) but the glue between it and any actual SSH session
does not exist.

## Why this is the right posture today

The Nodex use case is **read-only monitoring of user-owned servers
via direct credentials** (password or in-app private key). The user
has no need to delegate authentication from the iOS Keychain to a
remote shell prompt. Forwarding would:

1. **Expand attack surface** — a compromised remote server could
   request signatures for any identity the agent advertises,
   potentially logging into other servers as the user.
2. **Break the redaction model** — agent traffic carries identity
   blobs that aren't covered by `RedactionLogic`.
3. **Conflict with sacred rule 3** ("no outbound telemetry") — though
   technically agent forwarding is bidirectional control flow rather
   than telemetry, the spirit of "don't leak identity material off
   device" applies.

## Source-level guards (E5 commit)

Three `@Test` methods in
`QA/LogicChecks/Tests/NodexLogicChecksTests/AgentForwardingScopeChecksTests.swift`
lock in the dormancy:

1. `agentServerHandlerHasNoProductionInstantiations` — sweeps every
   production `.swift` file (excluding the definition file itself);
   asserts `AgentServerHandler(` does not appear. Catches any future
   caller constructing the handler.
2. `agentServerHandlerHasNoPipelineWiring` — heuristic: rejects any
   file co-referencing `addHandler` and `AgentServerHandler`. Catches
   pre-constructed handlers being added to a pipeline by name.
3. `forwardAgentFlagDefaultsToFalseAndDrivesNothing` — asserts the
   `forwardAgent: Bool = false` default in the configuration init and
   rejects any production file co-referencing `forwardAgent` with
   `AgentServerHandler` (catches an opt-in gate landing without
   review).

## When agent forwarding eventually lands

If/when a per-host opt-in surface for agent forwarding is added, the
implementer must:

1. Update this document with the gating UX (per-host toggle, default
   off, banner during the unlock prompt explaining the trust delegation).
2. Update `AgentForwardingScopeChecksTests` to permit the new wiring
   while still catching un-gated regressions (e.g. an "always-on" mode
   sneaking in via a future refactor).
3. Add redaction coverage for `AgentMessageType` payloads via
   `RedactionLogic` so identity blobs don't end up in
   `SSHDiagnostic`.
4. Verify: a compromised remote server prompting for signatures must
   produce a user-facing audit event, not a silent sign-and-respond.

## Dead code consideration

The 511 total lines under `Nodex/Services/SSH/Agent/` are dormant.
**Recommendation: keep them.** Reasons:

- The wire-protocol implementation is non-trivial; recreating it
  later would cost more than carrying it.
- The tests added in this iteration prevent accidental wiring without
  review.
- A `// MARK: - Reserved for future agent forwarding (gated)` comment
  could be added to AgentServerHandler.swift in a future iteration to
  make intent obvious to anyone navigating the file.
