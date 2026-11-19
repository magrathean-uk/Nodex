# Security Policy

## Scope

Nodex is an iOS application that connects directly to user-configured Linux
systems over SSH. This document describes the security-relevant boundaries
visible in the reviewed source. It is not a security audit or a statement that
every listed control has been independently verified.

The primary security-relevant areas are:

- SSH transport, authentication, host-key verification, command execution,
  and diagnostics under `Nodex/Services/SSH/`.
- Credential handling and persisted host-trust state under `Nodex/Models/`.
- The onboarding, known-host, and diagnostic interfaces under `Nodex/UI/`.
- StoreKit entitlement handling under `Nodex/Services/Subscription/`.

## Boundaries and Intended Properties

- An SSH host key must be verified before authentication and command execution.
  Unknown keys require an explicit trust decision, and a changed key blocks the
  connection.
- Device credentials use the iOS Keychain helper. The checked source confines
  Keychain calls to that helper, uses
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, and disables iCloud Keychain
  synchronisation for those queries.
- SSH diagnostics pass through redaction helpers. Passwords, tokens, private
  key blocks, URL user-info credentials, cookie values, and AWS access-key IDs
  are covered by repository regression checks.
- SSH agent forwarding is present as dormant infrastructure but is not wired
  into a production channel pipeline. Any activation requires an explicit
  security review.
- The app describes its normal connection path as direct SSH with no cloud
  relay or telemetry. User-configured health checks can still make network
  requests from the device to their configured endpoints.

## Reporting a Vulnerability

Report vulnerabilities by email to `contact@magrathean.uk` with the subject
`SECURITY: Nodex`. This reporting route is also stated in the published Nodex
[Terms of Service](https://magrathean.uk/solutions/nodex/terms/).

Do not include credentials, private keys, signing material, database dumps, or
unredacted diagnostic logs in a public issue. Include the affected
version/commit, platform, topology, reproduction steps, impact, and
redacted evidence.

## Scope & Safe Harbour

Magrathean will not pursue a good-faith researcher for security disclosures that:
- Target non-production test systems or researcher-owned environments;
- Avoid persistence, destructive changes, denial of service, and access to personal or customer data;
- Report promptly and permit reasonable time for remediation;
- Do not condition non-disclosure on financial compensation.

## Excluded Conduct

No safe harbour covers phishing, credential stuffing, accessing private production infrastructure, large-scale scanning, denial of service, or unlawful conduct.

## Scope Notes

Potential weaknesses in host-key handling, credential storage, secret
redaction, command construction, entitlement state, or unauthorised access to
user-configured hosts are in scope for review. The security posture of remote
hosts, their installed software, their networks, and user-supplied endpoint
configuration is outside the application code's control. A report that shows
Nodex can bypass an expected boundary remains relevant even when it involves a
configured remote system.
