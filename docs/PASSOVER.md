# Nodex passover

Single source of truth for picking this project up in a fresh chat. At every phase end rewrite sections 4-8 in place (State at most 40 lines) and append to section 11; git or the records folder keeps history.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Nodex`. Read this file and `~/.agents/skills/dev-workflow/SKILL.md`, verify current state and resume the approved target. Read section 10 only as needed. Select model and effort for the work; no new permission is needed at a phase transition.

## 2. Start checks (resolve drift within scope; escalate only genuine blockers)
- `date -u`; `echo $CLEAN_DEV_MODE` (external or internal: both allow full work; VMs and models need the 4TB).
- `git -C /Users/bolyki/dev/source/Nodex status -sb` matches the State table; no unexpected dirty files.
- Reconcile recorded jobs and ownership; do not stop another session's work.
- Before new dispatch, check relevant account capacity and occupancy; do not probe every account unnecessarily.

## 3. Goal
- Goal (G, 25 Nov 2026, D18-D21): fix all 16 open issues and add Home Screen and Lock Screen health widgets, then ship direct to App Store Connect (no TestFlight). 6.1.1 carries the key, credential, data-loss and guard fixes; 6.2.0 carries the widgets and the rest.
- Done when (commands): every issue below closed by a merged, reviewed commit; `swift test --package-path Packages/NodexCore` and `swift test --package-path QA/LogicChecks` pass and the "Nodex Dev" simulator build succeeds on the integrated main; `QA/ReleaseSmokeChecklist.md` recorded for each release; build uploaded and processed in App Store Connect (app 6759264620).
- Non-goals: features beyond the widgets; GitHub Releases; hosted CI.

## 4. State (at most 40 lines)
Checkpoint 1 Dec 2026 18:05 GMT (D116–D121): the Nodex 6.1.1-only persistent Codex Goal is active. Legacy dev-autopilot is disabled. Build 1 is preserved. The frozen build-2 gate passed and the Linux matrix is complete. Focused commerce and signing are pending. [Release receipt](/Users/bolyki/dev/records/Nodex/releases/6.1.1.md)
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main | separate feature lane | yes | yes | `1c6d7c2` at handoff. Widgets and the generated-harness failure remain on the later line. |
| lane-f1d-probe (/Volumes/4TB/dev/work/worktrees/Nodex-laneF1d) | separate feature lane | no | no | `8adeb44`; earlier review receipt is at `/Volumes/4TB/dev/work/jobs/nodex/laneF1d-review/detail.md`. Parked. |
| detached d54c9c3 (/Volumes/4TB/dev/work/worktrees/Nodex-release611) | Codex release lead | n/a | n/a | Frozen base of 6.1.1 (1); hold until qualification and submission. |
| release/6.1.1-build-2 (/Volumes/4TB/dev/work/worktrees/Nodex-release611-repair) | Codex release lead | no | yes | Frozen at `00fa3fd`, Fedora repair and build-2 identity. Fresh review and full local gate passed. |

App Store Connect: 6.1.0 live in the UK. 6.1.1 (1) is `VALID` and attached as build `403a5a1b-631d-4772-b555-9d9eac767c2e`, version `d81c0d59-e512-4e1b-94b9-a286ce1d1f22`, with `AFTER_APPROVAL` selected. Submission is pending qualification. IPA and archive: `/Volumes/4TB/dev/work/jobs/nodex/release611-archive` (preserved; manual export plist, D103).
6.1.1 live results: #8 and #18a (live2), #18b, #18c and #17 (live6), #7 single-send counts and #16 Services polling (live7). [Docker reconnect and foreground](/Users/bolyki/dev/records/Nodex/releases/6.1.1-docker.md) passed with an unchanged host key and independent host polls. [Real systemd](/Users/bolyki/dev/records/Nodex/releases/6.1.1-systemd.md) passed on Debian 13 and the repaired Fedora 44, AlmaLinux 9.8 and openSUSE Leap 16.1 routes. The physical iPhone installed and launched development-signed build 1. See the receipt for signed build 2, commerce and sandbox-device status.
Main after this run: post-merge check on 8c9a16e passed (LogicChecks BackgroundAlertingRuntime, HealthWidgetCacheRuntime, HealthWidgetAccessChecks 33 tests; unsigned Nodex Dev simulator build with NodexWidgets.appex embedded; /Volumes/4TB/dev/work/jobs/nodex/main-8c9a16e-check). Signed builds from main need provisioning with the App Group (F7).
Open PRs: none. Open issues: #26 (lows, I16) plus the widgets.
Worker ledger: `~/dev/records/nodex/worker-runs.tsv`. Uncommitted work: none on main.
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (770affe), release-2026-04-29, release-2026-05-06; v6.1.1 goes on d54c9c3 when it is submitted. No GitHub Releases.
Gate: no hosted CI (D24); targeted tests per lane, full gate once per release candidate (D25).

## 5. Milestones and next 3 actions
| Milestone | Scope | Status |
|---|---|---|
| 6.1.1 safety release | `d54c9c3` with the Fedora PTY fix in `00fa3fd` | Build 1 verified and attached. Build 2 has the full local gate and repaired Linux results. Commerce, signing and submission pending. |
| 6.2.0 widgets and the rest | lane F (F1-F8, F1b, F1c, F1d), I16, then smoke checklist, version bump, upload | parked in this lane. F1–F6 merged, F1d unmerged, F7/F8 and I16 pending. |

Next: 1. Finish the focused local StoreKit checks. 2. Sign and verify the build-2 archive and IPA. Apply device checks when the paired iPhone is reachable and capture any exact owner-only Sandbox dependency. 3. The assigned lead stages and submits the accepted build under D19, retains automatic release after approval, and records the submission or public readback. The portfolio coordinator owns dispatch for the later line.

Lanes (one branch per lane, one module, about 500 changed lines; a lane that grows splits; owned files are the start point, not a fence for genuinely needed callers):
| Lane | Issues | Owned files (main start point) | Tier | Wave |
|---|---|---|---|---|
| A storage and trust | #9, #10 | HostKeyTrustStore.swift, PersistentModels.swift, DataContainer.swift | A | 1 |
| B server detail and demo | #14, #15 | ServerDetailView.swift, AppViewModel+Demo.swift | A | 1 |
| C connection lifecycle | #8, #16 | AppViewModel+Connection.swift, +Helpers.swift, +Polling.swift, SSHConnectionErrorMapper.swift, SSHDiagnostic.swift | A | 1 |
| D keys and auth | #17, #18 | SSHKeyMaterialParser.swift, SSHAuthenticationCoordinator.swift | A | 1 |
| E parsers | #19, #21 | Parsers.swift, CommandSafety.swift (#21 needs a real Podman sample: capture one from a local Podman container) | B | 1 |
| G command guards | #7, then #13 | RealSSHExecutor.swift, AppViewModel+Services.swift, SSHRuntimePolicyLogic.swift; #13 the Docker, History, ServerDetail and Services views (after lane B merges); also D42: the Network live stream (Stores.swift monitorLoop) through the gate and stopping on auth or host-key errors, and the Happy Eyeballs authBox.promise overwrite in RealSSHExecutor | A for #7 | 2 |
| H snippets | #22 | SettingsState.swift, SettingsToolsSection.swift, +Helpers.swift (after lane C merges) | B | 2 |
| I release checks and low backlog | #23, #24, #26 | ReleaseProofTests.swift, MetricsStore.swift, OpenSSHKeyParser.swift, RedactionLogic.swift; #26 split by module, after lane E for Parsers.swift | B | 2 |
| F widgets | widgets (D21, D104) | slices F1-F8 in /Volumes/4TB/dev/work/jobs/nodex/laneF-plan/result.md; F1, F1b, F2 merged | A for F1, F2, F4, F6, F7 | 3 |

Issue bodies hold file and line evidence (`gh issue view <n> --repo magrathean-uk/Nodex`). Each fixer reads `~/.agents/skills/diagnosing-bugs/SKILL.md` and names a red-capable repro before any hypothesis. Each substantive lane gets one fresh-context correctness review on its frozen commit; Tier A lanes get it from the other provider (D25 drops the three Sonnet lens checks). Live check, once per release rather than per lane: run the simulator against a local Docker sshd container (password and EC key users, a rotated host key) for #7, #8, #16 and #18, then delete the container and shut the simulator down.
Reviews keep finding (paste into every coding brief): tests that copy app logic instead of calling it (a regression stays green); save-on-leave paths that clear or overwrite a stored credential on an untouched or incomplete edit; fixed IDs (demo UUID) reused for user-edited rows; Keychain read failure treated as absence; automatic callers (polls, live streams) that bypass the gate and re-offer a rejected credential; xcodebuild rewriting Package.resolved (revert, do not commit).
Also found in PR review, no issue filed, fold into the matching lane if cheap: HTTP rules on a host with neither curl nor wget report false recovery (background alerting); an empty `ss` listing from another network namespace suppresses port alerts (accepted, D10); the #28 test is a source-contract check, not a behaviour test (lane C).

## 6. Lanes and workers
Status 1 Dec 05:30 GMT (autopilot run 20261201T032141Z, D113-D115):
- Merged and pushed this run: F3 2cb5e03 (merge a3ce5e0), F4 0d9a537 (merge 8c9a16e, lead conflict resolution in HealthWidgetCacheWriter.swift).
- Live part 6 (release611-live6) PASS #18b, #18c, #17. Part 7 (release611-live7, claude-4) running at checkpoint, detached, outlives this run.
- F1d (laneF1d-w1, claude-3 Sonnet high): committed 8adeb44 on lane-f1d-probe (NodexCore BackgroundAlerting 16 and LogicChecks BackgroundAlertingRuntime 20 pass; red not shown, cap), not reviewed or merged.
- F7 (laneF7-w1) stopped after 15 s to free the large slot for part 7; brief stands.
- Lessons: build-gate shims fall through to an ungated build after BOLYKI_BUILD_GATE_WAIT (default 540 s); jobs under run-job set BOLYKI_BUILD_GATE_WAIT=2400 or more so they queue instead (the cause of D111's load 74-125). Launch run-job detached (`nohup run-job ... &`). Codex exec -o overwrites result.md with its final message: have checkers write a separate detail file. The app target lists every source file in project.pbxproj (D102). Load reached 270 at 03:46 from other projects; PreToolUse hooks time out then, so prefer file reads to shell calls.
- Deferred lists: D97, D101, D105 low 3, D107 speculative, F1b review low, D110, D112, D113 (F3 cancelled write low, Reset App queued first result medium, substring assertion low; F4 write-and-delete failure medium, Debug unlock medium, source wiring low), D114 (status text "Tap to reconnect" does not reconnect; Retry does).

## 7. Decisions
`/Users/bolyki/dev/source/Nodex/docs/DECISIONS.md` (append-only). Current release: D19, D102–D106, D114, D116–D121.

## 8. Waiting on G
The paired iPhone returned and launched the fresh development-signed build 1. A real Sandbox purchase/restore requires the account on that device. The action is in the digest. D19 authorises the lead to submit the exact accepted build direct to App Store Connect. The [release receipt](/Users/bolyki/dev/records/Nodex/releases/6.1.1.md) records the exact device and Apple state.

## 9. Project hard rules and external effects
- Push policy: standing grant in `~/AGENTS.md`; the global hooks run gitleaks on commit. No hosted CI: the workflow is removed and disabled (D24); the gate is local (section 4). Nothing deploys.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases (G, 25 Nov 2026). App Store: no TestFlight; upload and submit direct to App Store Connect (D19); submission is done from a lead chat, not the autopilot.
- Mac load rule (D22, updated D25): Nodex builds and tests are Mac-only (Swift with Apple SDKs, simulators; neither Civo nor `win-run` helps). One Nodex worker and one Mac build or test at a time, through the `hostload` shims (`xcode` pool, `xcodebuild -jobs 4`, `swift build -j 4` / `swift test -j 4`) and at most one booted simulator (`sim` pool); porn and TTS waiters go first and nothing running is pre-empted. No excessive testing (G, 28 Nov 2026: "yes run along. but don't do excessive testing to waste hours"): targeted tests per lane, the full gate once per release. Every worker brief repeats this rule.
- Dispatch (`~/.agents/ROUTING.md`): fan out reading and checking, not writing; a fix branch covers one module and about 500 changed lines; one fresh-context review per substantive change, Tier A changes (host keys, auth, credentials, storage schema) from the other provider (D25).
- External systems touched: App Store Connect via `asc` (app 6759264620).

## 10. Read only if needed
- `docs/development/release.md`, `QA/ReleaseSmokeChecklist.md`

## 11. Surprises and known issues (with evidence)
- 2026-12-01: live7's green first test sent zero commands. The rerun counted one send per action. Real systemd still needs separate `InvocationID` evidence. [Live7](/Volumes/4TB/dev/work/jobs/nodex/release611-live7/result.md)
- 2026-11-25: release docs said build 1 while HEAD is build 2; fixed by PR #30 (1fdcba9).
- 2026-11-25: hygiene pass done (see D1-D8): scaffolding, tags, decisions log.
- 2026-11-25: every hosted "Fast Checks" job since 22 Nov 22:33 UTC fails in 3 seconds with "recent account payments have failed or your spending limit needs to be increased" (run 45080276588); PRs #27 and #28 had passed minutes earlier. Shared cause of the three red PRs (#29-31); not a code fault (D9).
- 2026-11-28: lane B needed three review rounds: the server detail screen saves on leave, so every half-finished credential edit is a loss path; round 3 restructured it into one pure auth decision (D27).
- 2026-11-25: PRs #27-31 reviewed by fresh Codex reviewers (Tier A #28 and #29 included) with one re-check each; findings were fixed on the branches or recorded above (D10-D14).

## 12. Wind-down checklist
- Lanes write a final CHECKPOINT and stop; no session is archived or deleted (G does that).
- Jobs finish or stop with `run-job --kill <outdir>` on G's word; simulators and VMs you booted are shut down.
- Worktrees removed only when merged and clean (no `--force`); unmerged refs `git bundle`d to `$W/bundles/Nodex/` first (`W` per `~/AGENTS.md`).
- Move durable files out of `$TMPDIR` and builds. Save this file and the decisions log (commit with a pathspec).
