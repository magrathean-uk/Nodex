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
Checkpoint 1 Dec 2026 00:45 GMT (autopilot run 20261130T221924Z, D100-D107): lane I complete (I4c2, I17 merged); 6.1.1 (1) cut at d54c9c3, archived and uploaded to App Store Connect (build 403a5a1b-631d-4772-b555-9d9eac767c2e, VALID, attached to version 6.1.1 with its metadata, not submitted); lane F (widgets, 6.2.0) started: F1 5dbf549, F1b 7ed6e4f, F2 4babda7 merged. #26 stays open for its listed lows and I16.
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main | dev-autopilot (D25) | yes | yes | see git log |
| lane-f3-publish (/Volumes/4TB/dev/work/worktrees/Nodex-laneF3) | next run | no | no | empty branch at 09c271b; brief ready, never started (memory gate) |
| lane-f4-access (/Volumes/4TB/dev/work/worktrees/Nodex-laneF4) | next run | no | no | empty branch at 09c271b; brief ready, never started (memory gate) |
| detached d54c9c3 (/Volumes/4TB/dev/work/worktrees/Nodex-release611) | live pass | n/a | n/a | remove after the last 6.1.1 live pass |

App Store Connect (asc, 1 Dec 00:04 GMT): 6.1.0 live; 6.1.1 (1) uploaded and VALID, not submitted. IPA and archive: /Volumes/4TB/dev/work/jobs/nodex/release611-archive (manual export plist there; Xcode has no signed-in account, D103).
6.1.1 live simulator pass (Docker sshd, iOS 27.2 simulator): #8 host-key change PASS and #18 rejected credential hold PASS (release611-live2); #18 Retry after restoring the password (inconclusive: the harness tapped the status text), #18 pre-auth close, #17 EC PEM fingerprint, #7 sudo probe once and #16 polling resume NOT RUN: release611-live3 spent its 45 minutes on the shared Xcode slot, the memory gate and two compile errors in its temporary UI test, and ran nothing. Next live pass: keep the driver test file in the outdir (copy it in, never only in the worktree), compile it once first, start early in the run, at most three checks per job.
Gate on the 6.1.1 candidate: guards, NodexCore, LogicChecks 455, SSHRuntimeChecks 45 pass on ad93cda (gate611-a); app build failed there (I17 files missing from the project, fixed d54c9c3, D102); Release archive of d54c9c3 and the live pass's Nodex Dev build-for-testing succeeded.
Open PRs: none. Open issues: #26 (lows, I16) plus the widgets.
Worker ledger: `~/dev/records/nodex/worker-runs.tsv`. Uncommitted work: none.
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (770affe), release-2026-04-29, release-2026-05-06; v6.1.1 goes on d54c9c3 when it is submitted. No GitHub Releases.
Gate: no hosted CI (D24); targeted tests per lane, full gate once per release candidate (D25).

## 5. Milestones and next 3 actions
| Milestone | Scope | Status |
|---|---|---|
| 6.1.1 safety release | lanes A-E, G, H, I at d54c9c3 | uploaded, VALID; remaining live checks, then submission (section 8) |
| 6.2.0 widgets and the rest | lane F (F1-F8), I16, then smoke checklist, version bump, upload | in progress (F1, F1b, F2 merged) |

Next: 1. Finish the 6.1.1 live checks not yet passed (see State), relaunching the live-pass brief with only those checks (template /Volumes/4TB/dev/work/jobs/nodex/release611-live3/brief.md, large, claude-4 Sonnet high, 45 minutes); a defect found means a fix, build 2 and a new upload. 2. When they pass: tag v6.1.1 on d54c9c3, tick the smoke checklist record, remove the Nodex-release611 worktree, stop with `needs-g` for the submission (section 8). 3. In parallel: F3 and F4 from their ready briefs (/Volumes/4TB/dev/work/jobs/nodex/laneF3-w1/brief.md on claude-2, laneF4-w1/brief.md on claude-3; small, Sonnet high, BOLYKI_AGENT_GATE_WAIT=1800), each reviewed on codex2 (F4 Tier A before merge, F3 after merge); then F5 (widget views, medium; the F1 review's medium 2: a locked or unavailable display renders no health data; render the .stale state), F6 (Xcode target, entitlements, pbxproj: add Nodex/Shared/HealthWidgetCache.swift and Nodex/App/HealthWidgetCacheWriter.swift to the app target and the reader to the widget target), F7 (portal App Group and profiles; asc web needs an Apple Account web session, which may need G), F8 (signed device checks, needs a device), I16.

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
Status 1 Dec 00:45 GMT (autopilot run 20261130T221924Z, D100-D107):
- Merged and pushed: 6.1.1 prep afbc8c3 (D100), I17 8c04a7c, I4c2 ad93cda with lead fix 6842672 (D101), project fix d54c9c3 (D102), F1 5dbf549 (D105), F1b 7ed6e4f (merged-commit review laneF1b-review: fine), F2 4babda7 (D107).
- Running at checkpoint: release611-live3 (claude-4, outdir /Volumes/4TB/dev/work/jobs/nodex/release611-live3), see State for its outcome.
- Not started: laneF3-w1 and laneF4-w1 (exit 75: hostload refused for 20 minutes, compressor at 36% of memory). Relaunch with BOLYKI_AGENT_GATE_WAIT=1800 early in the next run.
- Lessons: the app target lists every source file in project.pbxproj (only NodexUITests is synchronised), so a brief that adds an app file must add it to the project or name the slice that will (D102); a live pass needs its harness scripts executable and its orchestration in the foreground, and loses about 20 minutes to the shared Xcode slot, so cap it at 45 minutes for at most three checks; Xcode has no signed-in account, so exports use the manual plist (D103).
- Deferred lists: D97, D101 (GPU-vs-GPU display priority, unreadable first temp input), D105 low 3, D107 medium (folded into F3) and speculative, F1b review low (tests omit zero and explicit HTTP failure readings).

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
