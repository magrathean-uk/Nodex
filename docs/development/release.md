# Nodex release workflow

Use [the release smoke checklist](../../QA/ReleaseSmokeChecklist.md) as the acceptance record. Keep VM disks, imported keys, signed archives, IPA files, `.xctestrun` files, logs, screenshots, and result bundles on the approved development drive outside this repository. A passing simulator test does not establish physical-device, StoreKit transaction, or production-server behavior.

For the current v5 submission, use marketing version `5.0.0`, build number `3`, and [`marketing/app-store/5.0.0/metadata`](../../marketing/app-store/5.0.0/metadata). The v5 “What’s New” text is in the version's `en-GB.json`. The earlier 4.0.1 review submission was canceled and its binary must not be selected for v5.

## Verify before archiving

1. Check `git status --short`, the version and build number in `Nodex.xcodeproj`, both shared schemes' `Products.storekit` reference, and the matching `marketing/app-store/<version>/metadata` directory.
2. Run the NodexCore and QA/LogicChecks SwiftPM suites, the Release simulator build, and the complete `Nodex Dev` UI suite on an iOS 27 simulator. Use explicit external SwiftPM scratch, Xcode DerivedData, package-cache, temporary, log, and result-bundle paths. The maintainer's 4TB workflow routes commands through Clean Development and the shared heavy-build lock with one compiler job.
3. Run the opt-in live key, password, and sudo UI checks against four isolated Linux VMs, one guest at a time. Record each guest's OS/version, host-key trust decision, SSH result, UI action result, and the `nodex-smoke.service` `InvocationID` before and after restart. Use a password-protected sudo account for valid and invalid password checks. Keep credentials out of the repository and review any failed run before retrying.
4. Review the named UI and marketing screenshot attachments in the external `.xcresult` bundle. Complete any physical-device, real StoreKit purchase/restore, background-scheduling, and production-host checks separately, or list the exact blocker in the release record.

## Archive and upload

Confirm that the Release configuration uses automatic signing and an unused version/build number. Build an iOS device archive with the `Nodex` scheme and export an IPA using [`ExportOptions.plist`](../../ExportOptions.plist); Xcode applies distribution signing during the App Store export. Set `-archivePath`, `-exportPath`, `-derivedDataPath`, and `-clonedSourcePackagesDirPath` to external-drive locations and keep the one-job resource limit. Inspect the archive and exported IPA version, build number, bundle ID, entitlement set, and signing result before upload.

If Xcode 27 cannot find an existing App Store profile during automatic export, check its active profile directory with `asc profiles local list`. For a verified matching profile and distribution certificate, create a temporary manual export-options plist on the artifact drive, install the profile only for the export, and remove that temporary installed copy afterward. Keep the source profile and signing material out of Git.

Validate the matching metadata directory with `asc metadata validate --dir marketing/app-store/<version>/metadata`, then preview the upload with `asc publish appstore --app 6759264620 --ipa <external-ipa> --version <version> --metadata-dir marketing/app-store/<version>/metadata --dry-run`. After the preview and local checks pass, run the same command with `--wait` in place of `--dry-run`. This uploads and attaches the build without `--submit`; App Store review submission is a separate decision. Verify the new build's processing state and version in App Store Connect and record the remote build ID. Apply and verify app-info metadata, including the live [Nodex privacy policy](https://nodexapp.eu/privacy/), if the upload command did not update it.

Finally, commit the source and documentation changes, push `main` without force, and verify the remote revision. Keep release evidence outside Git and note every skipped smoke check with its blocker.
