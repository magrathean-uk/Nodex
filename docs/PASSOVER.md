# Nodex passover

Current state and open items of the project. Decisions and their reasons are in [DECISIONS.md](DECISIONS.md); project rules are in [AGENTS.md](../AGENTS.md). At every phase end rewrite sections 3-8 in place and append to section 11; Git keeps the history.

## 1. Open me
Read this file and [AGENTS.md](../AGENTS.md), verify the current state and resume the approved target. Read section 10 only as needed.

## 2. Start checks (resolve drift within scope; escalate only genuine blockers)
- `git status -sb` matches the State table; no unexpected dirty files.
- Do not stop or change another session's work.

## 3. Goal
- No release is in progress. The last goal, fixing issues #26 and #32-#64 and shipping them in 2027.1.0, is done.
- Non-goals: GitHub Releases; hosted CI; TestFlight.

## 4. State (at most 40 lines)
2027.1.0 (build 7) has been live in the App Store since 20 December 2026. `main` carries that version, and the tag `v2027.1.0` is on its commit, 0b2c480.
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | yes | yes | Carries the live version. |
App Store Connect: app 6759264620. Metadata for 2027.1.0 is in `marketing/app-store/2027.1.0/metadata`; screenshots are in `artifacts/appstore-screens-2027.1.0`.
Version 6.1.2 was released without a tag (section 8).
Gate: no hosted CI; `QA/fast-checks.sh` plus the Nodex Dev UI suite once per release candidate.

## 5. Milestones and next actions
| Milestone | Scope | Status |
|---|---|---|
| 2027.1.0 (7) | iOS 27 redesign, the December review fixes and the Services running count | Live. |
Next: 1. Remove the work clones and fixture images of the 2027.1.0 release, which were kept until it was live. 2. Pick up new issues as they arrive.

## 6. Live checks
Live UI checks use disposable Docker containers (systemd, sshd, password sudo, `nodex-smoke.service`). Fedora containers fail PAM (`unix_chkpwd` returns AUTHINFO_UNAVAIL); use a Fedora VM for that guest.

## 7. Decisions
[DECISIONS.md](DECISIONS.md) (append-only). Current release: D125-D128.

## 8. Waiting on the owner
- Confirm from the release record which commit was uploaded as 6.1.2, so that it can be tagged.

## 9. Project hard rules and external effects
- No hosted CI: the workflow is removed and disabled (D24); the gate is local (section 4). Nothing deploys on a push.
- Release policy: tags are annotated `vX.Y.Z` on the shipped commit; no GitHub Releases. App Store: no TestFlight; upload and submit direct to App Store Connect (D19). Releasing an approved build is the owner's call.
- Load rule (D22, updated D25): the test suites and the app build need a Mac. Run one Nodex build or test at a time with four compiler jobs (`xcodebuild -jobs 4`, `swift test -j 4`) and at most one booted simulator. Run targeted tests per change and the full gate once per release.
- Review: a fix branch covers one module and about 500 changed lines, with one fresh review per substantive change. Changes to host keys, sign-in, credentials or the storage schema get an independent reviewer (D25).
- External systems touched: App Store Connect via `asc` (app 6759264620).

## 10. Read only if needed
- `docs/development/release.md`, `QA/ReleaseSmokeChecklist.md`

## 11. Surprises and known issues (with evidence)
- 2026-12-19: the UI suite had drifted from the app: trailing-aligned onboarding fields left the caret before the default port (tests typed 222222 and connected to port 22), the deferred-setup button became Save without connecting, Services opens on Failed when a unit has failed, and the Command Output result sits below the fold. Tests fixed on main (3e9c74c..d59ca76).
- 2026-12-19: the backlog scope wrongly said build 5 was not uploaded; it was approved and waiting for manual release. Always read `asc status` before planning a release.
- 2026-12-01: one live check passed although the app had sent no commands. The rerun counted one send per action. Real systemd still needs separate `InvocationID` evidence.
- 2026-11-25: release docs said build 1 while HEAD is build 2; fixed by PR #30 (1fdcba9).
- 2026-11-25: hygiene pass done (see D1-D8): scaffolding, tags, decisions log.
- 2026-11-25: hosted "Fast Checks" jobs failed in 3 seconds because of an account limit, not a code fault (D9). Hosted CI has since been removed (D24).
- 2026-11-28: lane B needed three review rounds: the server detail screen saves on leave, so every half-finished credential edit is a loss path; round 3 restructured it into one pure auth decision (D27).
- 2026-11-25: PRs #27-31 had fresh reviews with one re-check each; findings were fixed on the branches or recorded in D10-D14.

## 12. Wind-down checklist
- Shut down the simulators and VMs you booted.
- Remove worktrees only when merged and clean (no `--force`); keep a `git bundle` of unmerged refs first.
- Move durable files out of temporary and build folders. Save this file and the decisions log (commit with a pathspec).
