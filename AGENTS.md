# Nodex

Nodex is a free iPhone and iPad app that monitors Linux servers over SSH. It is agentless: it signs in with the user's own credentials, runs ordinary commands and reads what they print. A widget and background checks show the health of the servers, and a few actions (services, containers, power, tmux) change them, the ones that can do harm after a confirmation.

## Layout

| Path | What is there |
|---|---|
| `Nodex/App` | App entry, view model (split by subject into `AppViewModel+*.swift`), polling, background alerts, Shortcuts, telemetry set-up |
| `Nodex/Services/SSH` | Connection, sign-in, host-key check, terminal command runner, key parser, output parsers |
| `Nodex/Models` | Models, Keychain access, stores, SwiftData models and migration |
| `Nodex/UI` | SwiftUI screens and the design system |
| `NodexWidgets` | Health widget, fed through the App Group cache |
| `Packages/NodexCore` | Policies and parsers without UI or network. New decision logic goes here, because it can be tested in seconds |
| `Packages/SSHHybridKEX` | Our hybrid post-quantum key exchange |
| `Packages/SSHPlatformCrypto` | AES-CTR and RSA signatures over Apple's own frameworks, and over CryptoExtras on Linux |
| `Packages/swift-nio-ssh` | Vendored SSH library with local changes, listed in `docs/legal/third-party-notices.md` |
| `Packages/magrathean-stats`, `Packages/magrathean-telemetry` | Copies of shared packages. Report a defect; do not fix it here, because the next copy overwrites the change |
| `QA/LogicChecks` | Tests that compile and run app sources, and tests that scan them |
| `QA/SSHRuntimeChecks` | Tests of the real key parser, sign-in, host-key verifier and error mapper |
| `NodexUITests` | UI tests in demo mode |
| `fuzz` | Fuzz targets for Linux. Never part of a normal check |

## Commands

Xcode 27 and Swift 6; the deployment target is iOS 26. There is no lint or format command.

```bash
QA/fast-checks.sh --guards-only                          # seconds: no retired or secret files are tracked
swift test --package-path Packages/NodexCore             # policies and parsers
swift test --package-path QA/LogicChecks                 # app logic; needs three release tags, see below
swift test --package-path QA/SSHRuntimeChecks            # SSH, keys, sign-in, host keys
swift test --package-path Packages/swift-nio-ssh         # the vendored SSH library
swift test --package-path Packages/SSHHybridKEX          # the hybrid key exchange; needs a Mac
swift test --package-path Packages/SSHPlatformCrypto     # AES-CTR and RSA against the library used before
QA/fast-checks.sh                                        # the guards, these suites and those of the two telemetry packages
xcodebuild -project Nodex.xcodeproj -scheme "Nodex Dev" -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

- Start with the smallest check that covers the change: one package, or one `--filter`. A policy change needs `NodexCore`; a change under `Nodex/Services/SSH` needs `SSHRuntimeChecks` as well, and one in `Packages/swift-nio-ssh` needs its own suite and `SSHRuntimeChecks`.
- `LogicChecks` compiles small programs from the app's sources while it runs. It keeps them in the build folder and compiles a program again only when something in it changed, so the first run takes minutes and the next one far less. A change in `NodexCore` compiles all of them again.
- Termex has a sibling copy of `Packages/swift-nio-ssh`, `Packages/SSHHybridKEX` and the key code. A fix in one copy is checked against the other in the same task.
- The suites do not prove that the app compiles, so build the `Nodex Dev` scheme after changes under `Nodex/` or `NodexWidgets/`.
- `LogicChecks` reads the old data models from the tags `release-2026-05-06`, `v6.1.0` and `v2027.1.0` for the migration tests. In a shallow clone, fetch those tags first.
- UI tests run through the `Nodex Dev` scheme. The ones that need a real server skip themselves without a configuration (`.github/CONTRIBUTING.md`). A skipped test is not evidence.

### Which tests a change needs

Run these while you work, and `QA/fast-checks.sh` once before the merge. A file that is not listed runs everything.

| Changed | Run |
|---|---|
| Documents, `marketing/` | `QA/fast-checks.sh --guards-only` |
| A text, colour or spacing in a view | Build `Nodex Dev` and look at it |
| One file under `Nodex/` or `NodexWidgets/` | The `LogicChecks` suites that name the file, see below; then build `Nodex Dev` |
| `Models.swift`, `MetricsStore.swift`, `MetricRecordData.swift`, `Logging.swift` | All of `LogicChecks`, because about half of its programs use them |
| `Nodex/Services/SSH` | The `LogicChecks` suites that name the file, and `SSHRuntimeChecks` |
| `Packages/NodexCore` | `NodexCore` while you work; `LogicChecks` before the merge |
| `Packages/swift-nio-ssh`, `Packages/SSHPlatformCrypto` | The package's own suite and `SSHRuntimeChecks` |
| `Packages/SSHHybridKEX`, `Packages/magrathean-stats`, `Packages/magrathean-telemetry` | The package's own suite |

A logic test names each app file that it reads, so the name of the changed file finds its suites:

```bash
f='AppViewModel+ServiceActions.swift'
swift test --package-path QA/LogicChecks --filter "$(grep -l "/$f\"" QA/LogicChecks/Tests/NodexLogicChecksTests/*.swift | xargs grep -hoE '^(final class|struct) [A-Za-z]+Tests' | awk '{print $NF}' | sort -u | paste -sd'|' -)|CodeShapeTests|KeychainAccessibilityChecksTests|RepositorySecurityChecksTests|SourceRedactionChecksTests"
```

- The last four suites read the whole tree and compile nothing.
- Some files were split by subject, and their tests name the first file: `splitFiles` in `SourceHarness.swift` lists them. For `AppViewModel+Alerts.swift`, search for `AppViewModel+Services.swift` too.

### Adding a test

Add one when nothing else would notice the fault, and see it fail without the change. Put a further input of the same call into the table that is there. Do not test a test helper, exact wording, colour or layout, what VoiceOver says, or the text of a source file; run the code instead.

## Adding a file

- A new file under `Nodex/` or `NodexWidgets/` needs a file reference and a Sources entry in `Nodex.xcodeproj/project.pbxproj`; only `NodexUITests` picks files up by itself. A release candidate once passed every suite and did not build because of this.
- A file that a `LogicChecks` harness compiles goes into the `sourceFiles` list of that test. One that `SSHRuntimeChecks` needs gets a symbolic link in its `Sources` folder.
- Files in `Packages/` are found by themselves. Run `git status --ignored Packages` when you add a package, because an ignore rule there has hidden one before.

## What must stay true

1. **Agentless.** Nothing is installed on a server and no server configuration changes, except an action that the user asks for. That is the promise of the product.
2. **The host key comes first.** No credential is sent before the key matched a stored one or the user accepted it, and a changed key stops the connection. Anything else hands the password to whoever answers.
3. **One send per change.** A command that changes the server or uses sudo is never sent twice (`mayResend`). A lost answer is reported as "Outcome unknown", because a repeated restart or reboot does harm.
4. **The action belongs to its server.** Capture the server ID when a prompt opens and check it again before sending. The selection can change in between, also through a Shortcut.
5. **Secrets stay in the Keychain**, readable only on this device while it is unlocked, and only `Nodex/Models/Models.swift` calls the Keychain API. The sudo password travels as one line of terminal input: never in a command, a log, an error or a report.
6. **Unknown is not zero and not healthy.** Keep a fresh measurement, an unavailable one and an old one apart, in the models and on screen. "Could not check" must never look like "all clear".
7. **Server output is hostile input.** Parse without traps: no unchecked arithmetic or conversion on numbers that a server prints, and no value of a server in a command unless a validator accepted it. Quote with `ShellArgument.quote`.
8. **Telemetry carries no server data.** Anonymous usage events and crash reports are always on, behind a remote switch. They never hold host names, addresses, user names or command output. A new event also needs the privacy manifest, `README.md` and `.github/SECURITY.md` to stay true.
9. **Stored data migrates.** People update from every released version. A changed SwiftData model needs a schema version, a migration and a test.

`docs/architecture/ssh-command-pipeline.md` and `docs/architecture/background-alerting.md` hold the detail behind these.

## Data in tests, screenshots and reports

Use synthetic hosts, demo mode and invented names. This repository is public, so no real host name, address, user name, terminal output or key goes into a test, a screenshot, a document or a commit message. The only tracked screenshots are the images that `README.md` shows, in `artifacts/screenshots`; keep build archives, simulator results, store sets and other captures outside the repository.

## Needs separate approval

- Anything that reaches Apple: uploads, submission, listing text, screenshots, TestFlight. Read `docs/development/release.md` first.
- Tags, GitHub releases and version or build numbers.
- Connecting to a real server, also for a test.
- A change of the telemetry switch, of what is sent, or of where it goes.
- Changes to `LICENSE`, `NOTICE` and `docs/legal`. Vendored code keeps its licence headers, and each local change to it is listed in the notices.

## Decisions and state

`docs/DECISIONS.md` holds the decisions with their reasons: read the entry before you undo something that looks odd. `docs/PASSOVER.md` holds the current state. `docs/index.md` lists the rest.

## Done means

The change does what was asked, the smallest suite that covers it passes, and a new test fails without the change. The `Nodex Dev` scheme builds if app files changed, and documents that the change made untrue are corrected. Report package, simulator and device results separately, and say what did not run: a package test says nothing about a device.
