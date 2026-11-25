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
Checkpoint 25 Nov 2026 16:30 GMT.
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main | lead chat (autopilot paused, D23) | yes | yes | PRs #27-31 merged; 6.1.0 (2) is live |

App Store Connect (asc, 25 Nov 16:15 GMT): 6.1.0 READY_FOR_DISTRIBUTION and downloadable; builds 6.1.0 (1) and (2) VALID, (2) uploaded 19 Nov 08:22 GMT, so tag v6.1.0 on 770affe stands (inference: no later 6.1.0 build exists). Main is ahead of 6.1.0 by PRs #27-31.
Open PRs: none. Open issues: 16, all approved targets (section 5).
Running jobs: none. Worker ledger: `~/dev/records/nodex/worker-runs.tsv` (one TSV line per worker run).
Uncommitted work: none.
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (770affe), release-2026-04-29, release-2026-05-06. No GitHub Releases.
Gate: hosted CI is off (DEC-030); run the two `swift test` commands plus the "Nodex Dev" simulator `xcodebuild` build locally on each frozen commit (last on dce8488: NodexCore 76, LogicChecks 322, build succeeded).

## 5. Milestones and next 3 actions
| Milestone | Scope | Status |
|---|---|---|
| 6.1.1 safety release | lanes A-D and G below, then smoke checklist, version bump, upload | todo |
| 6.2.0 widgets and the rest | lanes E, F, H, I, then smoke checklist, version bump, upload | todo |

HOLD (25 Nov 16:47 GMT, D23): no Nodex Mac builds, tests or simulators until the herd chat says the WGEX host check is done; autopilot is disabled until then and its first run (claude-5, 16:39) was stopped before it dispatched anything.
Next: 1. Dispatch wave 1 (lanes A, B, C, D, E), one Mac lane at a time while `uptime` load is 24 or more (start with lane A), per the Mac load rule in section 9. 2. Integrate and review each lane as it lands; then wave 2 (G, H, then F and I). 3. When lanes A-D and G are merged, cut 6.1.1, upload with `asc` (docs/development/release.md) and stop with `needs-g` for the submission step (section 8).

Lanes (one branch per lane, one module, about 500 changed lines; a lane that grows splits; owned files are the start point, not a fence for genuinely needed callers):
| Lane | Issues | Owned files (main start point) | Tier | Wave |
|---|---|---|---|---|
| A storage and trust | #9, #10 | HostKeyTrustStore.swift, PersistentModels.swift, DataContainer.swift | A | 1 |
| B server detail and demo | #14, #15 | ServerDetailView.swift, AppViewModel+Demo.swift | A | 1 |
| C connection lifecycle | #8, #16 | AppViewModel+Connection.swift, +Helpers.swift, +Polling.swift, SSHConnectionErrorMapper.swift, SSHDiagnostic.swift | A | 1 |
| D keys and auth | #17, #18 | SSHKeyMaterialParser.swift, SSHAuthenticationCoordinator.swift | A | 1 |
| E parsers | #19, #21 | Parsers.swift, CommandSafety.swift (#21 needs a real Podman sample: capture one from a local Podman container) | B | 1 |
| G command guards | #7, then #13 | RealSSHExecutor.swift, AppViewModel+Services.swift, SSHRuntimePolicyLogic.swift; #13 the Docker, History, ServerDetail and Services views (after lane B merges) | A for #7 | 2 |
| H snippets | #22 | SettingsState.swift, SettingsToolsSection.swift, +Helpers.swift (after lane C merges) | B | 2 |
| I release checks and low backlog | #23, #24, #26 | ReleaseProofTests.swift, MetricsStore.swift, OpenSSHKeyParser.swift, RedactionLogic.swift; #26 split by module, after lane E for Parsers.swift | B | 2 |
| F widgets | widgets (D21) | new widget extension target, app-group cache written by the background check, project.pbxproj (integrate after the 6.1.1 cut) | B | 2 |

Issue bodies hold file and line evidence (`gh issue view <n> --repo magrathean-uk/Nodex`). Each fixer reads `~/.agents/skills/diagnosing-bugs/SKILL.md` and names a red-capable repro before any hypothesis. Until 9 Dec 2026 each substantive lane gets three read-only Sonnet lens checks (callers, failure paths, consistency) before its formal review; Tier A lanes get the formal review from Codex. Live checks for #7, #8, #16, #18 and #28: run the simulator against a local Docker sshd container (password and EC key users, a rotated host key), then delete the container.
Also found in PR review, no issue filed, fold into the matching lane if cheap: HTTP rules on a host with neither curl nor wget report false recovery (background alerting); an empty `ss` listing from another network namespace suppresses port alerts (accepted, D10); the #28 test is a source-contract check, not a behaviour test (lane C).

## 6. Lanes and workers
None active. The autopilot lead records each dispatched lane here (account, worktree under `$W/worktrees/Nodex-<lane>`, outdir under `$W/jobs/nodex/<lane>`).

## 7. Decisions
`/Users/bolyki/dev/source/Nodex/docs/DECISIONS.md` (append-only). Latest relevant: D21

## 8. Waiting on G
Nothing blocks work. App Store submission: G approved shipping direct to App Store Connect without TestFlight (D19). AGENTS.md has no Production autopilot section, so the autopilot uploads and prepares each version and stops with `needs-g`; a lead chat then submits it for review under D19 without asking G again.

## 9. Project hard rules and external effects
- Push policy: standing grant in `~/AGENTS.md`; the global hooks run gitleaks on commit. Nothing on GitHub that needs billing: hosted CI (`.github/workflows/fast-checks.yml`) stays off (DEC-030); the gate is local (section 4). Nothing deploys.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases (G, 25 Nov 2026). App Store: no TestFlight; upload and submit direct to App Store Connect (D19); submission is done from a lead chat, not the autopilot.
- Mac load rule (G, 25 Nov 2026 16:30, D22): Nodex builds and tests are Mac-only (Swift with Apple SDKs, simulators; the Civo box has no Swift toolchain). Run one Mac build or test at a time for this project, through `~/dev/planner/manager/slot`, with `xcodebuild -jobs 4` and `swift build -j 4` / `swift test -j 4`. Start no second Mac lane until `uptime` load is under 24. Read-only work (lens checks, reviews, diagnosis without builds) may run in parallel. Every worker brief repeats this rule.
- Dispatch (`~/.agents/ROUTING.md`, DEC-032/033): fan out reading and checking, not writing; a fix branch covers one module and about 500 changed lines. Until 9 Dec 2026 a substantive change gets three read-only Sonnet lens checks (callers, failure paths, consistency) before its formal review; Tier A changes (host keys, auth, credentials, storage schema) still get the other-provider review.
- External systems touched: App Store Connect via `asc` (app 6759264620).

## 10. Read only if needed
- `docs/development/release.md`, `QA/ReleaseSmokeChecklist.md`

## 11. Surprises and known issues (with evidence)
- 2026-11-25: release docs said build 1 while HEAD is build 2; fixed by PR #30 (1fdcba9).
- 2026-11-25: hygiene pass done (see D1-D8): scaffolding, tags, decisions log.
- 2026-11-25: every hosted "Fast Checks" job since 22 Nov 22:33 UTC fails in 3 seconds with "recent account payments have failed or your spending limit needs to be increased" (run 45080276588); PRs #27 and #28 had passed minutes earlier. Shared cause of the three red PRs (#29-31); not a code fault (D9).
- 2026-11-25: PRs #27-31 reviewed by fresh Codex reviewers (Tier A #28 and #29 included) with one re-check each; findings were fixed on the branches or recorded above (D10-D14).

## 12. Wind-down checklist
- Lanes write a final CHECKPOINT and stop; no session is archived or deleted (G does that).
- Jobs finish or stop with `run-job --kill <outdir>` on G's word; simulators and VMs you booted are shut down.
- Worktrees removed only when merged and clean (no `--force`); unmerged refs `git bundle`d to `$W/bundles/Nodex/` first (`W` per `~/AGENTS.md`).
- Move durable files out of `$TMPDIR` and builds. Save this file and the decisions log (commit with a pathspec).
