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
- Goal (G, 18-19 Dec 2026): fix every open issue (#26, #32-#64 from the December review) and ship them in 2027.1.0, replacing the already approved build 5 ("Resubmit all and do it proper").
- Done when: all issues closed by merged commits on main; NodexCore, LogicChecks and SSHRuntimeChecks pass; the Nodex Dev UI suite passes on an iOS 27.2 simulator against live SSH fixtures; new screenshots, What's New and build 6 are in App Store Connect and 2027.1.0 is submitted for review.
- Non-goals: GitHub Releases; hosted CI; TestFlight.

## 4. State (at most 40 lines)
Checkpoint 19 Dec 2026: all 34 issues closed; main carries 2027.1.0 build 6. Release record: `~/dev/state/nodex/release-2027.1.0-b6.md`; backlog scope: `~/dev/state/nodex/scope-2026-12-18.md`.
| Branch or worktree | Owner | Merged | Pushed | Notes |
|---|---|---|---|---|
| main | nodex lead | yes | yes | One clean main, no other branches. |
Work clones outside the repo: `~/dev/work/nodex-int` (integration checks) and `~/dev/work/nodex-build` (fixed build checkout). Remove them when the release is live.
App Store Connect (app 6759264620): 2027.1.0 build 5 was approved on 18 Dec and developer-rejected on 19 Dec so build 6 could replace it. Metadata for 2027.1.0 is in `marketing/app-store/2027.1.0/metadata`; screenshots are in `artifacts/appstore-screens-2027.1.0`.
Tags include `v6.1.0` and `v6.1.1`; `v2027.1.0` goes on the shipped commit when build 6 is submitted. No GitHub Releases.
Gate: no hosted CI; `QA/fast-checks.sh` plus the Nodex Dev UI suite once per release candidate.

## 5. Milestones and next 3 actions
| Milestone | Scope | Status |
|---|---|---|
| 2027.1.0 (6) | iOS 27 redesign plus the December review fixes | Being submitted; see the release record. |
Next: 1. Apple reviews 2027.1.0 (6); release type is manual, so release it once G approves. 2. Remove the work clones and fixture images after release. 3. Pick up new issues as they arrive.

## 6. Lanes and workers
Implementation went to Claude seats through `worker-route implement --run --work` (briefs in `~/dev/work/nodex-briefs`), at most two at a time; the lead reviewed, integrated, tested and merged. Live UI checks use disposable Docker containers in colima (systemd, sshd, password sudo, `nodex-smoke.service`); runner `~/dev/work/nodex-logs/rel6/ui-suite.sh`. Fedora containers fail PAM (`unix_chkpwd` returns AUTHINFO_UNAVAIL); use a Fedora VM for that guest.

## 7. Decisions
`/Users/bolyki/dev/source/Nodex/docs/DECISIONS.md` (append-only). Current release: D125-D127.

## 8. Waiting on G
Nothing until Apple's review outcome. Releasing an approved build is G's call.

## 9. Project hard rules and external effects
- Push policy: standing grant in `~/AGENTS.md`; the global hooks run gitleaks on commit. No hosted CI: the workflow is removed and disabled (D24); the gate is local (section 4). Nothing deploys.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases (G, 25 Nov 2026). App Store: no TestFlight; upload and submit direct to App Store Connect (D19); submission is done from a lead chat, not the autopilot.
- Mac load rule (D22, updated D25): Nodex builds and tests are Mac-only (Swift with Apple SDKs, simulators; neither Civo nor `win-run` helps). One Nodex worker and one Mac build or test at a time, through the `hostload` shims (`xcode` pool, `xcodebuild -jobs 4`, `swift build -j 4` / `swift test -j 4`) and at most one booted simulator (`sim` pool); porn and TTS waiters go first and nothing running is pre-empted. No excessive testing (G, 28 Nov 2026: "yes run along. but don't do excessive testing to waste hours"): targeted tests per lane, the full gate once per release. Every worker brief repeats this rule.
- Dispatch (`~/.agents/ROUTING.md`): fan out reading and checking, not writing; a fix branch covers one module and about 500 changed lines; one fresh-context review per substantive change, Tier A changes (host keys, auth, credentials, storage schema) from the other provider (D25).
- External systems touched: App Store Connect via `asc` (app 6759264620).

## 10. Read only if needed
- `docs/development/release.md`, `QA/ReleaseSmokeChecklist.md`

## 11. Surprises and known issues (with evidence)
- 2026-12-19: the UI suite had drifted from the app: trailing-aligned onboarding fields left the caret before the default port (tests typed 222222 and connected to port 22), the deferred-setup button became Save without connecting, Services opens on Failed when a unit has failed, and the Command Output result sits below the fold. Tests fixed on main (3e9c74c..d59ca76).
- 2026-12-19: the backlog scope wrongly said build 5 was not uploaded; it was approved and waiting for manual release. Always read `asc status` before planning a release.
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
