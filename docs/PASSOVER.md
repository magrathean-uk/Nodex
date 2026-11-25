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
| main (770affe) | lead | yes | yes | 6.1.0 build 2, synced with origin, clean |
| ai-review/bg-alert-unevaluated-rules | review | no | yes | draft PR #31 |
| ai-review/release-docs-build | review | no | yes | draft PR #30, fixes release docs to build 6.1.0 (2) |
| ai-review/systemctl-plain | review | no | yes | draft PR #29 |
| ai-review/hostkey-error-passthrough | review | no | yes | draft PR #28 |
| ai-review/empty-ss-ports | review | no | yes | draft PR #27 |

Running jobs (session ids, `run-job` outdirs): none.
Uncommitted work: none. No stashes, no extra worktrees.
Tags: v0.9, v1.1.0, v1.5, v4.0.0, v6.0.0, v6.1.0 (on 770affe), plus release-2026-04-29 and release-2026-05-06. No GitHub Releases.

## 5. Milestones and next 3 actions
| Milestone | Acceptance command | Status |
|---|---|---|
| 6.1.0 (2) prepared | fast checks above | done 2026-11-19 |
| 6.1.0 (2) uploaded to App Store Connect | `asc publish appstore --app 6759264620 ... --dry-run` then `--wait` (see docs/development/release.md) | not recorded in repo |

Next: 1. Review and merge or close draft PRs #27-31 (#30 first: docs still say build 1 on main). 2. Confirm the 6.1.0 (2) upload state in App Store Connect and record it. 3. Move v6.1.0 tag if a different commit was the one uploaded.

## 6. Lanes and workers
None active.

## 7. Decisions
`/Users/bolyki/dev/source/Nodex/docs/DECISIONS.md` (append-only). Latest relevant: D8

## 8. Waiting on G
Nothing.

## 9. Project hard rules and external effects
- Push policy: standing grant in `~/AGENTS.md`; the global hooks run gitleaks on commit. CI (`.github/workflows/fast-checks.yml`) only tests; nothing deploys.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases (G, 25 Nov 2026). App Store submission for review is G's separate decision.
- External systems touched: App Store Connect via `asc` (app 6759264620).

## 10. Read only if needed
- `docs/development/release.md`, `QA/ReleaseSmokeChecklist.md`

## 11. Surprises and known issues (with evidence)
- 2026-11-25: `docs/development/release.md` and `QA/ReleaseSmokeChecklist.md` on main still say build 1; HEAD is build 2 (fixed on the PR #30 branch).
- 2026-11-25: hygiene pass done (see D1-D8): scaffolding, tags, decisions log.

## 12. Wind-down checklist
- Lanes write a final CHECKPOINT and stop; no session is archived or deleted (G does that).
- Jobs finish or stop with `run-job --kill <outdir>` on G's word; simulators and VMs you booted are shut down.
- Worktrees removed only when merged and clean (no `--force`); unmerged refs `git bundle`d to `$W/bundles/Nodex/` first (`W` per `~/AGENTS.md`).
- Move durable files out of `$TMPDIR` and builds. Save this file and the decisions log (commit with a pathspec).
