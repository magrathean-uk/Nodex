# Nodex agent guide

Purpose: Nodex is a SwiftUI SSH client app: SSH transport on swift-nio-ssh, reusable policy in `Packages/NodexCore`, StoreKit entitlements.

## Work within the requested scope

Inspect `git status --short` before editing and preserve unrelated changes. Keep changes small and use existing conventions. Commits, pushes, installs, deployments, and live-service changes need authorization for that action. Authorization already given by the current task remains valid. Complete safe local work and necessary steps implied by the request without repeated confirmation. Historical plans do not grant new authority.

Use [the architecture overview](docs/architecture/overview.md) for ownership boundaries. Read the [SSH pipeline](docs/architecture/ssh-command-pipeline.md) when changing transport, authentication, commands, or sudo; read [background alerting](docs/architecture/background-alerting.md) for probes and notification delivery.

## Boundaries that matter

- Keep SSH transport, credential storage, host-key trust, StoreKit entitlements, and SwiftUI flows separate. Put reusable pure policies in `Packages/NodexCore/`.
- Do not accept unknown or changed host keys silently, weaken the device-only unlocked Keychain tier, or put passwords in command strings or logs.
- Keep diagnostics local. Do not add external crash or usage telemetry.
- Change `Packages/swift-nio-ssh/` only for an explicitly requested dependency update. Preserve dependency licenses and notices.
- Keep both shared schemes pointed at `Nodex/App/Resources/Products.storekit`.
- Keep generated state, credentials, logs, signing material, and local overrides out of commits. Preserve existing source, fixtures, assets, and operational evidence.
- Legal files (`LICENSE`, `NOTICE`, `docs/legal/`, contributor terms, copyright and
  attribution strings) are owner-controlled: change them only on the owner's explicit
  instruction.

## Validation

From the repository root, the fast checks used by CI are:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

Use `swift test --package-path QA/LogicChecks --filter <regex>` for focused regression work. There is no separate configured lint or formatter gate.

For local Xcode builds, source the shared build environment when available, using `NODEX_BUILD_ENV` or the sibling `../build-env.sh`. Use its existing cache paths; see [CONTRIBUTING.md](.github/CONTRIBUTING.md) for the build command and missing-helper behavior.

Run `NodexUITests` on `Nodex Dev` for UI flow changes. Complete [QA/ReleaseSmokeChecklist.md](QA/ReleaseSmokeChecklist.md) before release. Report skipped checks and their blockers. Source inspection, automated checks, simulator results, and device or live SSH acceptance are different evidence.

## Models

Claude Code (Fable, or Opus 5.5, for cross-cutting work and review; Sonnet 5.5 for routine implementation; Haiku 5.5 for exploration) or Codex `gpt-6.1-sol` (`gpt-6-luna` for swarm exploration). Keep changes small; distinguish local checks from device and live-service evidence.

<!-- clean-development-policy:v4 (clean-development 0.6.0; canonical: bolyki-dev/clean-development/docs/policy-snippet.md) -->
## Clean development (mandatory)

- Storage is routed for you: every zsh loads `~/dev/machine/env.zsh`; hooks pin the mode per session (`$CLEAN_DEV_MODE` is `external` when the 4TB is attached, else `internal`). Do not wrap commands, override or unset the routed variables.
- Temp files go to `$TMPDIR` (session scratch, deleted at session end), throwaway build output to `$CLEAN_DEV_BUILDS`, caches wherever their variables point. Never write caches, builds or temp files into `~`, `~/dev` or this repo outside its git-ignored build directories.
- Internal mode: before any download or build likely over 5 GB, stop and ask G (suggest waiting for the 4TB).
- This repo's `.clean-development.json` (schema v2) lists its git-ignored `buildDirs`/`depDirs`; keep it accurate when the build layout changes.
- No dot-folders in `~` or `~/dev`. `.env` files stay git-ignored; read them only when the task needs them; never commit them.

## Handoffs

Finish authorized implementation and relevant checks before reporting completion. State changed behavior, validation, and remaining gaps. Keep durable project guidance here and in the linked docs; do not add parallel instruction files or disposable reports to the source tree. Use bounded delegation when independent work benefits from it. Give workers distinct file ownership and concise tasks; handle simple work directly.

## Pending URL migration

The next release must apply [NEXT-RELEASE-URLS.md](NEXT-RELEASE-URLS.md): product sites moved to `https://magrathean.uk/solutions/<slug>/` and support addresses to `contact+<slug>@magrathean.uk`. Remove this section with that file once released.
