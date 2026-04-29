# Nodex Release Smoke Checklist

Run this lane before TestFlight or App Store submission when SSH, billing, onboarding, or navigation changed.

## Release proof interface

Local fast proof mirrors CI:

- Source `/Users/bolyki/dev/source/build-env.sh`.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Build the `Nodex Dev` scheme with `Nodex/App/Resources/Products.storekit`.
- Keep `DerivedData`, `.build`, runtime logs, keys, provisioning profiles, and local plist overrides untracked.

## Local build and fast checks

- Build the app target in Xcode for a current iOS simulator.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Confirm no SSH diagnostic output contains raw password, token, passphrase, or private-key blocks.

## First-run and onboarding

- Fresh simulator/device launch shows onboarding.
- Add a server using password auth.
- Add a server using imported key-data auth.
- Reject an unknown host-key prompt; connection must fail and no known-host row should be saved.
- Accept an unknown host-key prompt; connection should proceed and known-host state should persist.

## Connection and recovery

- Successful connect loads overview metrics.
- Manual refresh works from Overview, Network, Services, Docker, and Settings tabs.
- Disconnect/reconnect does not leave stale shell runners blocked.
- Simulated stale data is visibly different from live data.
- Host-key mismatch blocks connection and shows the mismatch alert.

## Sudo-required actions

- Prime sudo with a valid password and confirm a sudo-required service/container action succeeds.
- Prime sudo with an invalid password and confirm failure copy is clear.
- Confirm surfaced command text never includes the sudo password.

## Docker and premium gates

- Docker capability detection handles Docker, Podman, and missing runtime hosts.
- Premium-locked Docker actions show the paywall/lockout while core monitoring remains available.
- Premium-locked service actions do not block service status display.

## StoreKit sanity

- Product lookup succeeds against local StoreKit config.
- Purchase success sets active/trial entitlement state.
- Restore calls App Store sync and refreshes entitlement state.
- Dev unlock bypasses premium gates only in the intended build mode.

## Store assets

- Refresh screenshots only when UI or store-facing flows changed.
- Re-check deployment target and release metadata before archiving.
