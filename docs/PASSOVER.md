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
Checkpoint 29 Nov 2026 16:40 GMT (autopilot run 20261129T135702Z): lanes A (226e00c), B (bfe008f), C (3abc8eb), D (2cd76f1), E (345bf2f), G part 1 (3f5b163), G part 2 (c9e78ee), lane I slices I2 (192997c) and I1 (0074a8b) and QA guards (028ac6c) merged; #7, #8, #9, #10, #13, #14, #15, #16, #17, #18, #19, #21, #23, #24 closed. Lane H round 2 next (D61), then I3 and the app-build slices of lane I, then F.
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main | dev-autopilot (D25) | yes | yes | a5d1017; 6.1.0 (2) is live |
| lane-h-snippets, `/Volumes/4TB/dev/work/worktrees/Nodex-laneH` | lead | no | no | 22ae6d2; round 2 brief ready (D61) |
| lane-i3-keyparser (untracked test only); worktree Nodex-laneI3 | next lead | no | no | lane I (D52-D57); I2 merged 192997c, QA guards merged 028ac6c |

App Store Connect (asc, 25 Nov 16:15 GMT): 6.1.0 READY_FOR_DISTRIBUTION and downloadable; builds 6.1.0 (1) and (2) VALID, (2) uploaded 19 Nov 08:22 GMT, so tag v6.1.0 on 770affe stands (inference: no later 6.1.0 build exists). Main is ahead of 6.1.0 by PRs #27-31.
Open PRs: none. Open issues: 2 (#22, #26), both approved targets, plus the widgets.
Worker ledger: `~/dev/records/nodex/worker-runs.tsv` (one TSV line per worker run).
Uncommitted work: none.
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (770affe), release-2026-04-29, release-2026-05-06. No GitHub Releases.
Gate: no hosted CI (D24). Each lane runs only the targeted tests for what it changed (`swift test --filter`); the full gate (`QA/fast-checks.sh` plus the "Nodex Dev" simulator `xcodebuild` build) runs once on each release's frozen commit (D25; last full run on dce8488: NodexCore 76, LogicChecks 322, build succeeded).

## 5. Milestones and next 3 actions
| Milestone | Scope | Status |
|---|---|---|
| 6.1.1 safety release | lanes A-D and G below, then smoke checklist, version bump, upload | todo |
| 6.2.0 widgets and the rest | lanes E, F, H, I, then smoke checklist, version bump, upload | todo |

Resumed 28 Nov 2026 (D25): the herd chat gave Nodex the slot under G's DEC-046; the D23 hold is lifted and dev-autopilot owns the backlog.
Next: 1. Wave 2, one worker and one Mac build at a time (section 9): lane G part 2 (#13, running), then H, then F and I. 2. When lanes A-D and G are merged: one live simulator pass for #7, #8, #16 and #18, the full gate on the frozen commit, the smoke checklist, the 6.1.1 bump and an `asc` upload (docs/development/release.md); then stop with `needs-g` for the submission step (section 8).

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
| F widgets | widgets (D21) | new widget extension target, app-group cache written by the background check, project.pbxproj (integrate after the 6.1.1 cut) | B | 2 |

Issue bodies hold file and line evidence (`gh issue view <n> --repo magrathean-uk/Nodex`). Each fixer reads `~/.agents/skills/diagnosing-bugs/SKILL.md` and names a red-capable repro before any hypothesis. Each substantive lane gets one fresh-context correctness review on its frozen commit; Tier A lanes get it from the other provider (D25 drops the three Sonnet lens checks). Live check, once per release rather than per lane: run the simulator against a local Docker sshd container (password and EC key users, a rotated host key) for #7, #8, #16 and #18, then delete the container and shut the simulator down.
Reviews keep finding (paste into every coding brief): tests that copy app logic instead of calling it (a regression stays green); save-on-leave paths that clear or overwrite a stored credential on an untouched or incomplete edit; fixed IDs (demo UUID) reused for user-edited rows; Keychain read failure treated as absence; automatic callers (polls, live streams) that bypass the gate and re-offer a rejected credential; xcodebuild rewriting Package.resolved (revert, do not commit).
Also found in PR review, no issue filed, fold into the matching lane if cheap: HTTP rules on a host with neither curl nor wget report false recovery (background alerting); an empty `ss` listing from another network namespace suppresses port alerts (accepted, D10); the #28 test is a source-contract check, not a behaviour test (lane C).

## 6. Lanes and workers
Status 29 Nov 15:45 GMT (autopilot run 20261129T135702Z, D57-D58): QA guards merged 028ac6c (#23, #24 closed); lane G part 2 merged c9e78ee (#13 closed). Lane I slice I1 merged 0074a8b (D59, D60; #26 item 6). Lane H: laneH-w1 committed 22ae6d2 on lane-h-snippets (build succeeded); review laneH-review found high 1 (interleaved tmux sends), round 2 brief ready (D61). Running jobs: none.
Next, in order, one Nodex writer at a time (D54), each launched early in a lead run:
1. Done: lane G part 2 merged c9e78ee (D58).
2. Done: lane I slice I1 merged 0074a8b (D60).
3. Done: QA guards merged 028ac6c (D57).
4. Lane H round 2 `laneH-w2` (D61; brief /Volumes/4TB/dev/work/jobs/nodex/laneH-w2/brief.md; cwd worktree Nodex-laneH at 22ae6d2; claude-3 or claude-4 Sonnet high, BOLYKI_JOB_SIZE=medium, BOLYKI_JOB_TIMEOUT=3600, BOLYKI_AGENT_GATE_WAIT=1800, run-job --timeout 5600; launch first in the next lead run), then one targeted check of 22ae6d2..HEAD on codex2 (template /Volumes/4TB/dev/work/jobs/nodex/laneG2-check4/brief.md), rebase, merge, close #22, remove the worktree; then I3 (key-parser bounds; worktree Nodex-laneI3 holds only an untracked test file from `laneI3-w1`; relaunch with a shared `--scratch-path /Volumes/4TB/dev/work/jobs/nodex/spm/SSHRuntimeChecks` so BoringSSL is not rebuilt per worktree); then the app-build slices I10, I8, I7, I6, I5, I9, I11, I12 (with review2 medium 2 of lane G2), I4, then I13 after G2 and I14 after H (plan `/Volumes/4TB/dev/work/jobs/nodex/laneI-triage/result.md`); I16 deferred (D53).
Landed this run: I2+I15 merged 192997c (#26 items 9, 12, 40; progress comment on #26). Earlier note: launch `laneG2-w3` from its ready brief `/Volumes/4TB/dev/work/jobs/nodex/laneG2-w3/brief.md` (claude-3 Sonnet high, cwd the laneG2 worktree, BOLYKI_JOB_TIMEOUT=3600; the 10:39 launch was deferred with exit 75, no agent slot in 540 s, so give it BOLYKI_AGENT_GATE_WAIT=1800 and run-job --timeout 5600; it reuses derived data in `laneG2-w2/dd`, delete that after the round; launch it early in a lead run, as a worker started from a lead's background Bash appears to die after that lead ends: laneG2-w1), then a fix-diff review on codex2 (brief template `/Volumes/4TB/dev/work/jobs/nodex/laneG2-review/brief.md`), merge, close #13, then lane H. Round 2 scope (D50): review `laneG2-review` blockers 1-2 and mediums 3-5; round 1 66e1fb4 by `laneG2-w2` after `laneG2-w1` died uncommitted; lane H brief ready at `/Volumes/4TB/dev/work/jobs/nodex/laneH-w1/brief.md`, D51; earlier: worktree Nodex-laneG2, branch lane-g2-confirm from 3f5b163, D47); next its review (Tier B: one fresh-context review on another account, codex2 after its 08:26 reset), merge, close #13; then lanes H, F, I. Lane G part 1 merged 3f5b163 (29 Nov 08:19 GMT, D49): round 1 `laneG-w1` 998d786, review `laneG-review` blockers 1-4 (D46); round 2 `laneG-w2` db8936b, review `laneG-review2` blockers 1-2 (D48); round 3 `laneG-w3` 1250130, review `laneG-review3` merge; listed items in D49; live-check steps for the release pass in the three writers' result.md. Lane E merged 345bf2f (29 Nov 05:33 GMT, D44): round 1 `laneE-w1` 1a822ba (parsing moved to NodexCore DockerOutputParser; fixtures Podman 6.2.0 and Docker 29.5.2), review `laneE-review` 2 blockers; round 2 `laneE-w2` 3e52b23 (D43), review `laneE-review2` merge; lows 1-4 and speculative 5-6 listed (D44). Lane G brief to write next: template `/Volumes/4TB/dev/work/jobs/nodex/laneD-w3/brief.md`. Round 1 `laneE-w1` 1a822ba (parsing moved to NodexCore DockerOutputParser; fixtures Podman 6.2.0 and Docker 29.5.2), review `laneE-review`: blockers 1-2, mediums 3-4, lows 5-6. Lane D merged 2cd76f1 (29 Nov 04:38 GMT, D42): round 3 `laneD-w3` 83d9703, review on codex2 stopped twice on the OpenAI content filter (`laneD-review3`, `-review3b`, D41), so `laneD-review3c` ran on claude-1 Opus xhigh: verdict merge; low 1 and the Happy Eyeballs bug moved to lane G, speculative 2 listed. Round 2 `laneD-w2` 7796358, review `laneD-review2b` (the first `laneD-review2` died with the previous lead, exit 143): blockers 1-4, mediums 5-6, lows 7-8. Round 2 was laneD-w2 (claude-3 Opus xhigh, started 02:11 GMT, outdir `/Volumes/4TB/dev/work/jobs/nodex/laneD-w2`, worktree `/Volumes/4TB/dev/work/worktrees/Nodex-laneD`, D39: CryptoKit-only EC PEM, prompt pre-auth close in the production pipeline, close after a credential offer is an auth failure, reconnect loop stops on auth failure); next its fix-diff review on codex2. Round 1 `laneD-w1` 398358b (claude-3 Opus high; added QA/SSHRuntimeChecks to fast-checks, D38), review `laneD-review`: blockers 1-5, medium 6, low 7. Lane E brief ready at `/Volumes/4TB/dev/work/jobs/nodex/laneE-w1/brief.md` (Podman sample captured from quay.io/podman/stable in a privileged colima container; worktree Nodex-laneE from main after lane D merges). Lane C merged 3abc8eb (29 Nov 01:27 GMT): round 5 `laneC-w5` f1c06b4 (claude-3), `laneC-review5` verdict merge; listed, not fixed: review5 medium 1 (deleting or onboarding-testing one profile releases the presenter hold for sibling profiles of the same host:port, so an automatic connect to a sibling can show a trust prompt again; verification still fails closed), review5 low 2 (onboarding source-order check survives a commented-out call), review4 low 4 (stale-tap test misses the SwiftUI button wiring), w4/w5 remaining edges in their result.md. Lane C history: round 4 `laneC-w4` b6aeb9e (claude-4), review `laneC-review4`: blocker 1 (presenter hold outlives a deleted profile; D37), medium 2, lows 3-4. Earlier: Lane C round 4 brief ready at `/Volumes/4TB/dev/work/jobs/nodex/laneC-w4/brief.md` (D36: main-actor presentation and state invariants, Connect carries server ID); launch on a Claude account with room (claude-3 after its 5-hour reset at 00:49, or claude-1/claude-4 at 10% weekly), Opus xhigh, cwd the lane C worktree. Round 3 `laneC-w3` at d4ad48d (user-only release, transport check, HostKeyHoldRefusal), review `laneC-review3b` (review3 was a mis-briefed launch, killed). Round 2 Round 2 `laneC-w2` at 349774c (gate HostKeyGatedSSHClient), review `laneC-review2`: blockers 1 (automatic callers release the hold) and 2 (admitted request reaches the transport after the hold), medium 3, low 4. Round 1 `laneC-w1` at 3e8c081, review `laneC-review`: blocker 1 host-key hold bypass, mediums 2-4, speculative 5; D34) (worktree `/Volumes/4TB/dev/work/worktrees/Nodex-laneC`, branch lane-c-connection from bfe008f; brief includes lane B review-5 medium 3 and review-7 medium 1, D32). Next: round 4 writer, its fix-diff review on codex2 (Tier A; about 12% weekly, resets 29 Nov 08:26), merge, close #8 and #16; findings below blocker are listed (D36). Lane D brief ready at `/Volumes/4TB/dev/work/jobs/nodex/laneD-w1/brief.md` (D33; worktree `/Volumes/4TB/dev/work/worktrees/Nodex-laneD`, branch lane-d-keys-auth, create from main after lane C merges).
- Lane A: merged 226e00c (20e6d91 #9, 226e00c #10), codex2 review clean; worktrees removed.
- Lane B: merged bfe008f (round 7 2ec3e0f, codex2 review7 verdict merge; medium 1 to lane C, low 2 listed, D32); worktrees removed. History: branch lane-b-detail-demo was at a815616 in `/Volumes/4TB/dev/work/worktrees/Nodex-laneB` (base 226e00c; main has since gained docs-only commits, so rebase before the fast-forward). Writers on claude-3 (outdirs `/Volumes/4TB/dev/work/jobs/nodex/laneB-w1` to `-w6`); reviews on codex2 (`laneB-review`, `-review2` to `-review6`). Rounds 4-6 (D28-D30) fixed the round-3 to round-5 blockers; round 6 (D30) made ServerPersistenceStore.commitCredentials the only path that changes credential references. Round 7 scope is D31: background and toggle writers mutate only their own fields on the current row by ID (review6 finding 1), with a red-then-green test; then one fix-diff review on codex2, then rebase, merge, close #14 and #15 with the SHA. Listed, not fixed: review6 speculative 2, review3 medium 4 and low 5 (D28), w6 remaining edges in its result.md. Writer brief template: `/Volumes/4TB/dev/work/jobs/nodex/laneB-w6/brief.md`.
- Launch note: start `run-job` from a 2-hour background Bash call (`run_in_background: true, timeout: 7200000`); a REPL `$` call moved to the background is killed at 10 minutes (laneA-w1, exit 143).
Accounts (D25): workers on `claude-1` to `claude-5` and `codex2` only; the `codex` account takes no work (G, DEC-046). A Claude-written Tier A lane is reviewed on `codex2`, a `codex2`-written one on a Claude account. Capacity on 28 Nov 15:42 GMT: claude-3 100% weekly (then spent on three Opus lane B runs), claude-4 36%, claude-1 13%, claude-2 and claude-5 at the 5% floor (reset 29 Nov 09:00 and 30 Nov 09:00), codex2 18% before four reviews (resets 29 Nov 08:26).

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
