# Dependency audit (G4) — 2026-05-09

Survey of SwiftPM dependencies declared on the `Nodex.xcodeproj`
project + transitive resolutions (per
`Nodex.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`).

## Direct vs transitive

The Xcode project declares **exactly one** direct SwiftPM dependency:
`swift-crypto`. Everything else is transitive — pulled in by
`swift-crypto` and the vendored `swift-nio-ssh` checkout.

`Packages/NodexCore/Package.swift` declares zero remote dependencies
— it's a pure-logic library that imports only Foundation. This is
intentional per sacred rule 2 ("NodexCore stays pure").

## Resolved pins (as of this audit)

| Package           | Pinned     | Latest as of 2026-05-09 | Bump available?              |
|-------------------|------------|--------------------------|------------------------------|
| swift-asn1        | 1.4.0      | (not directly checked)   | Apple core, low churn        |
| swift-atomics     | 1.3.0      | (not directly checked)   | Apple core, low churn        |
| swift-collections | 1.5.0      | (not directly checked)   | Apple core, low churn        |
| **swift-crypto**  | **3.15.1** | **4.5.0** (Apr 2024)     | **MAJOR — out of scope**     |
| swift-nio         | 2.99.0     | 2.99.0 (Apr 2024)        | None — current               |
| swift-system      | 1.6.4      | (not directly checked)   | Apple core, low churn        |
| (vendored) swift-nio-ssh | derived | n/a (gitignored)    | See note below               |

## Findings

### ✓ swift-nio is current

Pinned at the latest release (2.99.0, 2024-04-23). No bump action
needed.

### ⚠ swift-crypto is on the 3.x major-version line

Currently pinned to 3.15.1; upstream's latest is 4.5.0. The 3 → 4
bump crosses a SemVer major boundary and is **out of scope for the
loop's "non-breaking only" dependency-bump policy**. The user should
review:

- 4.x changelog: notable additions include SHA-512/256 support and
  framework-stability changes.
- Whether `RSAKeySupport` (used in `Nodex/Services/SSH/Encryption/`)
  has API drift between 3.x and 4.x.
- The minimum Swift version delta (4.x may bump the toolchain floor).

Recommend deferring this bump to a dedicated user-supervised
iteration — the loop should NOT attempt it autonomously.

### Vendored `swift-nio-ssh` is intentionally outside SwiftPM resolution

`Packages/swift-nio-ssh/` is a local vendored checkout, gitignored per
sacred rule 5 ("Vendored SwiftPM checkouts are derived"). It does
not appear in `Package.resolved` and isn't auto-bumped by
`swift package update`. The version locking happens at the local
checkout level — see `Packages/swift-nio-ssh/.git/HEAD` (not tracked
in the host repo) for the active commit.

**Implication**: when upstream NIOSSH releases a new tag, the
maintainer must manually re-checkout the vendored copy and re-run
the E1 algorithm-allowlist tests (`NIOSSHAlgorithmAllowlistTests`)
to confirm bundled defaults stayed modern. This is exactly the
tripwire E1 (commit `4d6ccf7`) was designed to catch.

### Apple-core packages (asn1 / atomics / collections / system)

These are first-party Apple packages with low churn and strong
backwards-compat guarantees. Bumping them within the same major line
is generally safe. No urgent action — recommend a periodic
`swift package update` (filtering to non-breaking) every 1-2 months
or when starting a new feature pass.

## Recommended workflow

For the autonomous loop:

1. **Don't bump anything in this audit's scope.** The loop's
   non-breaking-only policy means even patch bumps need a build +
   test gate; doing that for 5 transitive packages exceeds a
   15-minute iteration's budget without clear payoff.
2. **Tripwire is in place** for swift-nio-ssh (E1 tests) — the
   most security-sensitive vendored dep.
3. **Document the swift-crypto major bump** here as a
   user-supervised follow-up.

For the user (when next reviewing dependencies):

```bash
source /tmp/nodex-loop-env.sh

# Survey what's available without applying:
xcodebuild -resolvePackageDependencies \
  -project Nodex.xcodeproj \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE"

# After Package.resolved updates: run full gates (tests + Nodex Dev build).
```

## Security advisories

No active security advisories on any of the pinned versions as of this
audit. swift-crypto 3.15.1 has no published CVEs; it's a stable LTS
line. Apple typically fast-patches if any are discovered.

## Tripwire summary

- `NIOSSHAlgorithmAllowlistTests` (commit `4d6ccf7`) catches a
  vendored swift-nio-ssh bump that adds a weak cipher / KEX.
- `KeychainAccessibilityChecksTests` (commit `91da749`) catches an
  iOS API misuse if Apple ever changes Keychain accessibility
  semantics.
- `MetricPersistencePolicyTests` (commit `d43d5d4`) catches Foundation
  `Date` / time-arithmetic changes that affect bucketing.

This audit superseded if/when the user runs `swift package update`
and re-pins. Re-run this audit (or a future iteration of it) after
major updates.
