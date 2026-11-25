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
- Goal: ship Nodex 6.1.0 (build 2) to the App Store and keep main releasable.
- Done when (commands): `swift test --package-path Packages/NodexCore` and `swift test --package-path QA/LogicChecks` pass; `QA/ReleaseSmokeChecklist.md` recorded; build processed in App Store Connect.
- Non-goals: new features; GitHub Releases (G does not want them); production-style deploys (none exist).

## 4. State (at most 40 lines)
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main (f4f392f) | lead | yes | yes | 6.1.0 build 2 plus PRs #27-31 squash-merged (last code commit dce8488), synced with origin |

Open PRs: none (#27-31 all merged 2026-11-25; their branches deleted). Open issues: 16 (section 5).
Running jobs (session ids, `run-job` outdirs): none.
Uncommitted work: none. No stashes, no extra worktrees (review and fix worktrees removed).
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (on 770affe), plus release-2026-04-29 and release-2026-05-06. No GitHub Releases.
Gate: hosted GitHub Actions cannot start (account billing, D9); the gate is the two `swift test` commands plus the "Nodex Dev" simulator `xcodebuild` build, run locally (run on main dce8488: NodexCore 76 tests, LogicChecks 322 tests, build succeeded).

## 5. Milestones and next 3 actions
| Milestone | Acceptance command | Status |
|---|---|---|
| 6.1.0 (2) prepared | fast checks above | done 2026-11-19 |
| 6.1.0 (2) uploaded to App Store Connect | `asc publish appstore --app 6759264620 ... --dry-run` then `--wait` (see docs/development/release.md) | not recorded in repo |

Next: 1. Confirm the 6.1.0 (2) upload state in App Store Connect and record it; move the v6.1.0 tag if another commit was uploaded. 2. G picks which backlog items below become approved targets (none are approved yet; do not implement them unprompted). 3. Live-device checks that source-only fixes still need: host-key mismatch alert shows once and reconnect stops (#28), `systemctl` listings on an old systemd host such as CentOS 7 (#29), background alerts across a locked-device cycle (#31).

Open backlog (GitHub issues, all filed by review agents on 2026-11-22, all still present on main):
- #7 Mutating and sudo commands can run twice after a shell timeout or failure (high, Tier A, needs a live SSH check)
- #8 Host-key follow-ups after PR #28: first poll after optimistic connect, distro probe after TCP failure, Auto-connect re-prompt, Services poll after Retry (Tier A)
- #9 Deleting a server removes the trusted host key for other servers on the same host and port (Tier A)
- #10 SwiftData load failure silently falls back to an in-memory store, dropping servers and host-key trust (Tier A)
- #13 Destructive power, service, container and history actions run without confirmation
- #14 Server detail auto-save on disappear re-saves a deleted server's key and can delete the saved password (Tier A)
- #15 Disabling demo mode leaves the demo server saved
- #16 Services, Alerts and Docker polling stops after background or reconnect
- #17 EC PEM private keys pass import but fail at connect (Tier A)
- #18 Connection closed before authentication is reported as authentication failure and stops reconnect (Tier A)
- #19 Docker stats memory, network and block IO always parse as zero
- #21 Podman container list may parse with empty IDs and names (needs a real Podman sample)
- #22 Snippets ignore insert-only and confirmation modes and always submit
- #23 Generated-state and secret guard misses directories and secret files (the workflow half is moot while hosted CI is off)
- #24 Release checklist code-shape invariants have no enforcing check
- #26 Low-severity review backlog (roll-up of about 40 items)
Found while reviewing PRs, no issue filed: HTTP rules on a host with neither curl nor wget report false recovery and drop the acknowledgement (same on main before and after #31); an empty `ss` listing from a separate network namespace suppresses port alerts (D10); the #28 test is a source-contract check, not a behaviour test.

## 6. Lanes and workers
None active.

## 7. Decisions
`/Users/bolyki/dev/source/Nodex/docs/DECISIONS.md` (append-only). Latest relevant: D17

## 8. Waiting on G
Nothing blocks work. Hosted CI stays off by portfolio rule (bolyki-dev DEC-030; D17), so the GitHub Actions billing item needs no decision. G picks which backlog issues become approved targets.

## 9. Project hard rules and external effects
- Push policy: standing grant in `~/AGENTS.md`; the global hooks run gitleaks on commit. Nothing on GitHub that needs billing: hosted CI (`.github/workflows/fast-checks.yml`) stays off (DEC-030); the gate is local (section 4). Nothing deploys.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases (G, 25 Nov 2026). App Store submission for review is G's separate decision.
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
