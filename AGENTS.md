# Nodex agent context

<!-- clean-development-policy:v6 -->
Purpose: SwiftUI iOS SSH client (swift-nio-ssh transport, `Packages/NodexCore` pure policies, StoreKit entitlements). App Store app 6759264620; no server deployment.

## Commands
- Fast checks (local only, no hosted CI): `QA/fast-checks.sh`, or `swift test --package-path` with `Packages/NodexCore`, `QA/LogicChecks` and `QA/SSHRuntimeChecks` (real key parser and auth handler against vendored swift-nio-ssh; one test: add `--filter <regex>`).
- Xcode builds: `NODEX_BUILD_ENV` or sibling `../build-env.sh`; see `.github/CONTRIBUTING.md`. UI tests run on the `Nodex Dev` scheme.
- No lint or formatter gate.

## Constraints
- Host-key verification distinguishes trusted, unknown and changed keys. Credentials use the device-only unlocked Keychain tier. Diagnostics stay local.
- `Packages/swift-nio-ssh/` is vendored with its licences and notices; do not edit it casually.
- Both shared schemes reference `Nodex/App/Resources/Products.storekit`.
- Keep archives, IPAs, xcresult bundles, logs, screenshots and VM disks outside the repo (`docs/development/release.md`).
- Approved targets follow `~/AGENTS.md`; production N/A (App Store submission is G's decision).

## Done when
- The fast-check commands pass; release work also follows `QA/ReleaseSmokeChecklist.md`. Simulator, source and live-device results are different evidence; say which you have.

## Pointers
- Passover `docs/PASSOVER.md`, decisions `docs/DECISIONS.md`.
- `docs/architecture/overview.md`, `ssh-command-pipeline.md`, `background-alerting.md`; `docs/development/release.md`.
- Site and legal pages: https://magrathean.uk/solutions/nodex/ ; support `contact+nodex@magrathean.uk`.
