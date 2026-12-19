# Nodex release workflow

Use [the release smoke checklist](../../QA/ReleaseSmokeChecklist.md) as the acceptance record. Keep VM disks, imported keys, signed archives, IPA files, `.xctestrun` files, logs, screenshots, and result bundles on the approved development drive outside this repository. A passing simulator test does not establish physical-device or production-server behavior.

The current release candidate is marketing version `2027.1.0`, build number `6`, the iOS 27 redesign with the December 2026 review fixes. Build 5 was approved on 18 December 2026 without those fixes and was developer-rejected so build 6 could replace it. Its App Store metadata, including What’s New and keywords, waits for the maintainer’s approval before a `marketing/app-store/2027.1.0/metadata` directory is added. Its screenshots are in [`artifacts/appstore-screens-2027.1.0`](../../artifacts/appstore-screens-2027.1.0). The earlier metadata directories record their respective releases.

Nodex is free, and every feature is available without a subscription or in-app purchase.

## Verify before archiving

1. Check `git status --short`, the version and build number in `Nodex.xcodeproj`, the shared schemes, and the matching `marketing/app-store/<version>/metadata` directory.
2. Run the NodexCore, QA/LogicChecks and QA/SSHRuntimeChecks SwiftPM suites, the Release simulator build, and the `Nodex Dev` UI suite on an iOS 27.2 simulator. Use explicit routed paths for SwiftPM scratch, Xcode DerivedData, package cache, temporary files, logs, and result bundles. Keep Xcode's package checkouts at `$SWIFTPM_SHARED_CACHE/Nodex` for both resolution and builds, preserving the locked dependency versions. On the maintainer's machine, admit SwiftPM and Xcode through `hostload run --pool xcode --strict --wait 2400 -- <command>` and use four compiler jobs. Use the sim gate to keep at most one simulator booted.
3. Run the opt-in live key, password, and sudo UI checks against four isolated Linux VMs, one guest at a time. Record each guest's OS/version, host-key trust decision, SSH result, UI action result, and the `nodex-smoke.service` `InvocationID` before and after restart. Use a password-protected sudo account for valid and invalid password checks. Keep credentials out of the repository and review any failed run before retrying.
4. Confirm a clean install and an upgrade both expose Docker and service actions and CSV export without purchase prompts. Confirm destructive actions still require their normal confirmation and operations still respect server capabilities. Complete physical-device, background-scheduling, and production-host checks separately, or list the exact blocker in the release record.

## Archive and upload

Confirm that the Release configuration uses automatic signing and an unused version/build number. Build an iOS device archive with the `Nodex` scheme and export an IPA using [`ExportOptions.plist`](../../ExportOptions.plist). Xcode applies distribution signing during the App Store export. Set `-archivePath`, `-exportPath`, `-derivedDataPath`, and `-clonedSourcePackagesDirPath` to routed locations and hold one Xcode slot. Inspect the archive and exported IPA version, build number, bundle ID, entitlement set, and signing result before upload.

If Xcode 27 cannot find an existing App Store profile during automatic export, check its active profile directory with `asc profiles local list`. For a verified matching profile and distribution certificate, create a temporary manual export-options plist on the artifact drive, install the profile only for the export, and remove that temporary installed copy afterward. Keep the source profile and signing material out of Git.

Validate the matching metadata directory with `asc metadata validate --dir marketing/app-store/<version>/metadata`, then preview the upload with `asc publish appstore --app 6759264620 --ipa <external-ipa> --version <version> --metadata-dir marketing/app-store/<version>/metadata --dry-run`. After the preview and local checks pass, run the same command with `--wait` in place of `--dry-run`. This uploads and attaches the build without `--submit`; App Store review submission is a separate decision. Verify the new build's processing state and version in App Store Connect and record the remote build ID. Apply and verify app-info metadata, including the live [Nodex privacy policy](https://magrathean.uk/solutions/nodex/privacy/), if the upload command did not update it.

Commit the source and documentation changes on `main` and record the commit for the release lead. Keep release evidence outside Git and record the reason for each skipped smoke check.
