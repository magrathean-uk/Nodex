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
Checkpoint 1 Dec 2026 03:20 GMT (autopilot run 20261201T005935Z, D109-D112): 6.1.1 (1) uploaded and VALID, not submitted; its remaining live checks ran nothing again (parts 4 and 5, machine load and harness). Lane F: F1c 2fc3897, F5 plus F6 a6f54cf merged and pushed (widget views, NodexWidgets extension target, App Group entitlements on both targets); F3 and F4 fix rounds finishing now.
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main | dev-autopilot (D25) | yes | yes | a6f54cf |
| lane-f3-publish (/Volumes/4TB/dev/work/worktrees/Nodex-laneF3) | job laneF3-fix3 (claude-4) | no | no | eb99d56 reviewed (laneF3-review); fix WIP 1e96f70; job squashes to one commit |
| lane-f4-access (/Volumes/4TB/dev/work/worktrees/Nodex-laneF4) | job laneF4-fix3 (claude-2) | no | no | 387a62e reviewed (laneF4-review2); fix WIP 2b5b31e; job squashes to one commit |
| detached d54c9c3 (/Volumes/4TB/dev/work/worktrees/Nodex-release611) | live pass | n/a | n/a | remove after the last 6.1.1 live pass |

App Store Connect: 6.1.0 live; 6.1.1 (1) uploaded VALID (build 403a5a1b-631d-4772-b555-9d9eac767c2e), attached to version 6.1.1, not submitted. IPA and archive: /Volumes/4TB/dev/work/jobs/nodex/release611-archive (manual export plist, D103).
6.1.1 live simulator pass: #8 PASS and #18a PASS (release611-live2). Still owed: #18b Retry after restoring the password, #18c pre-auth close, #17 EC PEM fingerprint (driver and orchestrator ready in /Volumes/4TB/dev/work/jobs/nodex/release611-live5), then #7 sudo probe once and #16 polling resume. Parts 3 to 5 ran nothing (D108, D111).
Main after this run: NodexCore HealthWidget and BackgroundAlerting 50 of 50 pass on a6f54cf; unsigned Nodex Dev simulator build with embedded NodexWidgets.appex passed on befb0c3 (laneF6-w1/build.log). Signed builds from main now need provisioning with the App Group (F7).
Open PRs: none. Open issues: #26 (lows, I16) plus the widgets.
Worker ledger: `~/dev/records/nodex/worker-runs.tsv`. Uncommitted work: none on main.
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (770affe), release-2026-04-29, release-2026-05-06; v6.1.1 goes on d54c9c3 when it is submitted. No GitHub Releases.
Gate: no hosted CI (D24); targeted tests per lane, full gate once per release candidate (D25).

## 5. Milestones and next 3 actions
| Milestone | Scope | Status |
|---|---|---|
| 6.1.1 safety release | lanes A-E, G, H, I at d54c9c3 | uploaded, VALID; remaining live checks, then submission (section 8) |
| 6.2.0 widgets and the rest | lane F (F1-F8, F1b, F1c, F1d), I16, then smoke checklist, version bump, upload | in progress: F1, F1b, F1c, F2, F5, F6 merged; F3, F4 fixes finishing |

Next: 1. First, as the only Nodex job in the run: the 6.1.1 live checks #18b, #18c, #17 from /Volumes/4TB/dev/work/jobs/nodex/release611-live5 (driver/, orch.sh, setup2.sh; read its result.md "For the next run"): every long step launched as `nohup run-job <dir> -- bash <script> >/dev/null 2>&1 </dev/null &` and polled by .done, build-for-testing with ARCHS=arm64 ONLY_ACTIVE_ARCH=YES, large, Opus high on claude-4, 60 minutes; then #7 and #16 likewise. If a quiet Mac cannot be had, the lead chat may weigh submitting on the unit, runtime and partial live evidence (D111). When they pass: tag v6.1.1 on d54c9c3, tick the smoke checklist record, remove the Nodex-release611 worktree, stop with `needs-g` for the submission (section 8). 2. Read laneF3-fix3 and laneF4-fix3 results; one targeted fix-diff check each on codex2 (F4 Tier A before merge; F3 too, before merge, since its fix changes the writer); merge both, run the LogicChecks filters 'BackgroundAlertingRuntime|HealthWidgetCacheRuntime|HealthWidgetAccessChecks' once on main and one unsigned Nodex Dev simulator build (F3 and F4 compile in the app only there). 3. F1d (small, NodexCore probe text and AppViewModel catch-up: systemctl --full --no-pager, the catch-up does not clear a service alert without a reading; D112), then F7 (portal: widget bundle ID, App Group, assign to both IDs, development and App Store profiles for both IDs per the F6 review; asc web needs an Apple Account web session, which may need G), F8 (signed device checks), I16.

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
Status 1 Dec 03:20 GMT (autopilot run 20261201T005935Z, D109-D112):
- Merged and pushed this run: F1c 2cf15aa (merge 2fc3897), F5 5a08c26 + 74f338d + lead cap edit decce17, F6 befb0c3 (merge a6f54cf).
- Running at checkpoint (detached, outlive this run): laneF3-fix3 (claude-4 Sonnet high, /Volumes/4TB/dev/work/jobs/nodex/laneF3-fix3), laneF4-fix3 (claude-2 Sonnet high, /Volumes/4TB/dev/work/jobs/nodex/laneF4-fix3). Each squashes its branch to one tested commit and writes result.md.
- Lessons: run-job must be launched detached (`nohup run-job ... &`) from a lead or worker tool shell: a shell call held open is killed at the tool's limit or when the script fails, and TERM reaches the job (live5, laneF3-fix2, laneF4-fix2). Small jobs (30-minute cap) cannot hold a LogicChecks run under load (about 7 minutes plus the Xcode queue): size LogicChecks work as medium. Do not run lane F work beside the live pass: the Mac reached load 74 to 125 and tool hooks timed out. The app target lists every source file in project.pbxproj (D102).
- Deferred lists: D97, D101, D105 low 3, D107 speculative, F1b review low, D110 (F5 residual: more than 59 timeline boundaries; F4 medium 3 Debug dev unlock, low 4 source-text wiring test), D112 (F6 low NO_PAYWALL in Debug widget).

## 7. Decisions
`/Users/bolyki/dev/source/Nodex/docs/DECISIONS.md` (append-only). Latest relevant: D25

## 8. Waiting on G
Nothing blocks work. App Store submission: G approved shipping direct to App Store Connect without TestFlight (D19). AGENTS.md has no Production autopilot section, so the autopilot uploads and prepares each version and stops with `needs-g`; the herd chat (which sequences Nodex under DEC-046) then wakes this project's lead chat, which submits it for review under D19 without asking G again.

## 9. Project hard rules and external effects
- Push policy: standing grant in `~/AGENTS.md`; the global hooks run gitleaks on commit. No hosted CI: the workflow is removed and disabled (D24); the gate is local (section 4). Nothing deploys.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases (G, 25 Nov 2026). App Store: no TestFlight; upload and submit direct to App Store Connect (D19); submission is done from a lead chat, not the autopilot.
- Mac load rule (D22, updated D25): Nodex builds and tests are Mac-only (Swift with Apple SDKs, simulators; neither Civo nor `win-run` helps). One Nodex worker and one Mac build or test at a time, through the `hostload` shims (`xcode` pool, `xcodebuild -jobs 4`, `swift build -j 4` / `swift test -j 4`) and at most one booted simulator (`sim` pool); porn and TTS waiters go first and nothing running is pre-empted. No excessive testing (G, 28 Nov 2026: "yes run along. but don't do excessive testing to waste hours"): targeted tests per lane, the full gate once per release. Every worker brief repeats this rule.
- Dispatch (`~/.agents/ROUTING.md`): fan out reading and checking, not writing; a fix branch covers one module and about 500 changed lines; one fresh-context review per substantive change, Tier A changes (host keys, auth, credentials, storage schema) from the other provider (D25).
- External systems touched: App Store Connect via `asc` (app 6759264620).

## 10. Read only if needed
- `docs/development/release.md`, `QA/ReleaseSmokeChecklist.md`

## 11. Surprises and known issues (with evidence)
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
