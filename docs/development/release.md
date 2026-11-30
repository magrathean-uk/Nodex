# Nodex release workflow

Use [the release smoke checklist](../../QA/ReleaseSmokeChecklist.md) as the acceptance record. Keep VM disks, imported keys, signed archives, IPA files, `.xctestrun` files, logs, screenshots, and result bundles on the approved development drive outside this repository. A passing simulator test does not establish physical-device, StoreKit transaction, or production-server behavior.

For the current release candidate, use marketing version `6.1.1`, build number `1`, and [`marketing/app-store/6.1.1/metadata`](../../marketing/app-store/6.1.1/metadata). The “What’s New” text is in `metadata/version/6.1.1/en-GB.json`. The earlier metadata directories record their respective releases.

V6 replaces new yearly purchases with a US $9.99 one-time Full Access product and an
optional free seven-day trial of every app feature. The trial ends automatically without
a charge. The purchase screen uses the Termex layout with Nodex branding and feature
copy; the localized price, purchase and trial actions, and restore controls stay together.
Existing permanent purchases remain restorable, and legacy yearly purchases retain
access through their verified expiry.

Trial restoration depends on the original verified purchase history from the same Apple
purchase account. Local StoreKit checks must cover the original seven-day boundary,
expired trial restoration, and app data reset/reinstall without a new trial. Record real
Apple sandbox/device reinstall and account restoration separately; local tests alone do
not establish behavior for every Apple account or StoreKit condition.

## Verify before archiving

1. Check `git status --short`, the version and build number in `Nodex.xcodeproj`, both shared schemes' `Products.storekit` reference, and the matching `marketing/app-store/<version>/metadata` directory.
2. Run the NodexCore and QA/LogicChecks SwiftPM suites, the Release simulator build, and the `Nodex Dev` UI suite on an iOS 27.2 simulator. Use explicit external SwiftPM scratch, Xcode DerivedData, package-cache, temporary, log, and result-bundle paths. Keep Xcode's package checkouts at `$SWIFTPM_SHARED_CACHE/Nodex` for both resolution and builds, preserving the routed environment variable and locked dependency versions. On the maintainer's machine, wrap build, test, archive and simulator commands with `~/.agents/skills/plan/scripts/hostload.sh run --label nodex-release -- <command>` and use one compiler job.
3. Run the opt-in live key, password, and sudo UI checks against four isolated Linux VMs, one guest at a time. Record each guest's OS/version, host-key trust decision, SSH result, UI action result, and the `nodex-smoke.service` `InvocationID` before and after restart. Use a password-protected sudo account for valid and invalid password checks. Keep credentials out of the repository and review any failed run before retrying.
4. Run the focused commerce UI checks with the local StoreKit configuration, including price/trial disclosure, both pinned actions, dismissal, trial-to-lifetime upgrade, restoration, and expired-trial restoration. Review the named light and dark paywall attachments in the external `.xcresult` bundles and use the matching final screen for each product's ASC review screenshot. Complete any physical-device, Apple sandbox purchase/restore/reinstall, background-scheduling, and production-host checks separately, or list the exact blocker in the release record.

## Archive and upload

Confirm that the Release configuration uses automatic signing and an unused version/build number. Build an iOS device archive with the `Nodex` scheme and export an IPA using [`ExportOptions.plist`](../../ExportOptions.plist); Xcode applies distribution signing during the App Store export. Set `-archivePath`, `-exportPath`, `-derivedDataPath`, and `-clonedSourcePackagesDirPath` to external-drive locations and keep the one-job resource limit. Inspect the archive and exported IPA version, build number, bundle ID, entitlement set, and signing result before upload.

If Xcode 27 cannot find an existing App Store profile during automatic export, check its active profile directory with `asc profiles local list`. For a verified matching profile and distribution certificate, create a temporary manual export-options plist on the artifact drive, install the profile only for the export, and remove that temporary installed copy afterward. Keep the source profile and signing material out of Git.

Validate the matching metadata directory with `asc metadata validate --dir marketing/app-store/<version>/metadata`, then preview the upload with `asc publish appstore --app 6759264620 --ipa <external-ipa> --version <version> --metadata-dir marketing/app-store/<version>/metadata --dry-run`. After the preview and local checks pass, run the same command with `--wait` in place of `--dry-run`. This uploads and attaches the build without `--submit`; App Store review submission is a separate decision. Verify the new build's processing state and version in App Store Connect and record the remote build ID. Apply and verify app-info metadata, including the live [Nodex privacy policy](https://magrathean.uk/solutions/nodex/privacy/), if the upload command did not update it.

Commit the source and documentation changes on `main` and record the commit for the release lead. Keep release evidence outside Git and record the reason for each skipped smoke check.
