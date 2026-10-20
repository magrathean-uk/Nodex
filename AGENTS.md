# Nodex agent guide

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

<!-- clean-development-policy:v2 (canonical text: ~/dev/source/dev-bootstrap/snippets/clean-development-policy.md) -->
## Clean development (mandatory)

This project follows [Clean Development](https://github.com/magrathean-uk/clean-development) and the machine rule that nothing creates tool state under `~` (only the allow-listed agent homes).

- Load `~/dev/machine/env.zsh`; `~/.zshenv` does this for every zsh. Machine storage preferences live in `~/dev/machine/storage.conf`; workspace navigation is in `~/dev/START-HERE.md`.
- New sessions select `/Volumes/4TB/machine/cache` when the configured volume is actually mounted and writable, otherwise `~/dev/machine/cache` for ordinary smaller work. Use routed `DEVCACHE`, `CLEAN_DEVELOPMENT_{ROOT,CACHE_ROOT,BUILD_ROOT,SCRATCH_ROOT}`, `BOLYKI_DEV_LIBS` and `TMPDIR`; builds and scratch are beneath the selected cache. Keep active-session destinations fixed; stop if required storage disappears. Other users configure their own volume and fallback.
- SpecieX, large video/model jobs and VMs require external storage; never use internal fallback. Persistent labs, credentials, installed toolchains, source and final deliverables are not disposable caches.
- All active Git entry points belong under `~/dev/source/`, third-party repositories in `source/third-party/`, websites in `source/magrathean/`, and Teslatlas products/docs in `source/teslatlas-service/`. Do not read, scan, move or edit `~/dev/porn`.
- Preserve routed tool homes/caches, caller overrides and SDK/toolchain choices. Never unset or bypass routing. Scrubbed environments must restore the reviewed routing before cache-writing tools run; preserve intentional hermetic Git/Cargo isolation.
- Run builds, tests, installs and anything else that writes caches or build output through Clean Development: `clean-development run --session session-only -- <command>`. Follow its docs and keep its receipts.
- Do not add installers or scripts that default into `~` (`~/.cargo`, `~/.rustup`, `~/.cache`, `~/.npm`, `~/.swiftpm`, `~/.gradle`, ...) and do not hardcode `$HOME` paths for caches; use the routed variables.
- Before finishing, run `dev-env-check`, `dev-projects-check` and `dev-audit`; require passing environment/project checks and no new home-audit entries compared with the task baseline. Fix violations your work caused.

## Handoffs

Finish authorized implementation and relevant checks before reporting completion. State changed behavior, validation, and remaining gaps. Keep durable project guidance here and in the linked docs; do not add parallel instruction files or disposable reports to the source tree. Use bounded delegation when independent work benefits from it. Give workers distinct file ownership and concise tasks; handle simple work directly.

## Pending URL migration

The next release must apply [NEXT-RELEASE-URLS.md](NEXT-RELEASE-URLS.md): product sites moved to `https://magrathean.uk/solutions/<slug>/` and support addresses to `contact+<slug>@magrathean.uk`. Remove this section with that file once released.
