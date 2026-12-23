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
- The device connects to a server directly over SSH, with no cloud relay.
  Background health checks also open a TCP connection from the device to the SSH
  port, and request each web address that a health rule names, if the address is
  public. The server itself requests private addresses and runs the uptime checks.
- The public IP lookup is a setting of each server and off for new ones. When it
  is on, the server itself asks `api.ipify.org` for its address and, if that
  fails, `ipv4.icanhazip.com`, `ifconfig.me`, `checkip.amazonaws.com` and
  `resolver1.opendns.com`. These services see the address of the server and the
  time of the request.

## Telemetry

Nodex sends anonymous usage events to `data.magrathean.uk` and crash reports to
`crash.magrathean.uk`. Both are always on and there is no setting for them. The
only gate is a remote switch, `https://data.magrathean.uk/config.json`, which the
app reads at launch and when it returns to the foreground. It fails closed:
without a recent answer that allows it, nothing is sent. Nodex puts no server
names, addresses, user names, service names or command output in either.

Usage events wait on the device until at least the next day (UTC). These are all
of them:

- Active, once a day: app version, iOS or iPadOS major version, device class,
  language and region.
- First launch: app version.
- Main tabs opened, and failed connections, each with a rough count per day.
- Setup, once a day: number of servers as a range, whether they use a password, a
  key or both, and the fixed value `linux`.
- Appearance setting, once a day: system, light or dark.
- Metric view opened: CPU, memory, disk or history.
- Service action: start, stop, restart or status, without the service name.

Crashes, terminations for memory use and the diagnostics that iOS collects
through MetricKit are reported. A report holds stack traces, the app version and
build, and technical facts about the device, such as its model and system
version. User, install and device identifiers are removed, and free text passes
through a redactor before the report is stored for upload.

## Reporting a Vulnerability

Do not open a public issue, discussion or pull request for a suspected
vulnerability.

Report vulnerabilities by email to `contact@magrathean.uk` with the subject
`SECURITY: Nodex`. This reporting route is also stated in the published Nodex
[Terms of Service](https://magrathean.uk/solutions/nodex/terms/).

Include the affected version/commit, platform, topology, reproduction steps,
impact, and redacted evidence. Leave out credentials, private keys, signing
material, database dumps, and unredacted diagnostic logs.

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
redaction, command construction, telemetry content, server access controls, or unauthorised access to
user-configured hosts are in scope for review. The security posture of remote
hosts, their installed software, their networks, and user-supplied endpoint
configuration is outside the application code's control. A report that shows
Nodex can bypass an expected boundary remains relevant even when it involves a
configured remote system.
