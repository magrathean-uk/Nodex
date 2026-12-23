# Nodex release workflow

Use [the release smoke checklist](../../QA/ReleaseSmokeChecklist.md) as the acceptance record. Keep VM disks, imported keys, signed archives, IPA files, `.xctestrun` files, logs, test screenshots, and result bundles outside this repository. The only tracked screenshots are the sets made for the App Store, one folder per release under `artifacts/`. A passing simulator test does not establish physical-device or production-server behavior.

In this guide `<version>` is the `MARKETING_VERSION` in `Nodex.xcodeproj`, and the build number is `CURRENT_PROJECT_VERSION`. Each release has its own `marketing/app-store/<version>/metadata` directory; the maintainer approves its text, including What’s New and keywords, before it is uploaded. Leave the directories of earlier releases unchanged. Listing text that is corrected between releases waits in `marketing/app-store/next/metadata`, without What’s New; start the directory of the coming release from it.

Nodex is free, and every feature is available without a subscription or in-app purchase.

## Verify before archiving

1. Check the version and build number in `Nodex.xcodeproj`, the shared schemes, and the matching `marketing/app-store/<version>/metadata` directory.
2. Run the NodexCore, QA/LogicChecks and QA/SSHRuntimeChecks SwiftPM suites, the Release simulator build, and the `Nodex Dev` UI suite on an iOS 27.2 simulator. `QA/fast-checks.sh` runs the guards and the three suites; [CONTRIBUTING.md](../../.github/CONTRIBUTING.md) has the `xcodebuild` command. Use the same package checkouts for resolution and builds, preserving the locked dependency versions. Use four compiler jobs and keep at most one simulator booted.
3. Run the opt-in live key, password, and sudo UI checks against four isolated Linux VMs, one guest at a time. Record each guest's OS/version, host-key trust decision, SSH result, UI action result, and the `nodex-smoke.service` `InvocationID` before and after restart. Use a password-protected sudo account for valid and invalid password checks. Keep credentials out of the repository and review any failed run before retrying.
4. Confirm a clean install and an upgrade both expose Docker and service actions and CSV export without purchase prompts. Confirm destructive actions still require their normal confirmation and operations still respect server capabilities. Complete physical-device, background-scheduling, and production-host checks separately, or list the exact blocker in the release record.
5. Commit the source and documentation changes on `main`. Then `git status --short` must print nothing: archive only from a clean checkout of that commit, and record the commit.

## Archive and upload

Confirm that the Release configuration uses automatic signing and an unused version/build number. Build an iOS device archive with the `Nodex` scheme and export an IPA using [`ExportOptions.plist`](../../ExportOptions.plist). Xcode applies distribution signing during the App Store export. Set `-archivePath` and `-exportPath` to locations outside the repository. Inspect the archive and exported IPA version, build number, bundle ID, entitlement set, and signing result before upload.

If Xcode 27 cannot find an existing App Store profile during automatic export, check its active profile directory with `asc profiles local list`. For a verified matching profile and distribution certificate, create a temporary manual export-options plist outside the repository, install the profile only for the export, and remove that temporary installed copy afterward. Keep the source profile and signing material out of Git.

Validate the matching metadata directory with `asc metadata validate --dir marketing/app-store/<version>/metadata`, then preview the upload with `asc publish appstore --app 6759264620 --ipa <external-ipa> --version <version> --metadata-dir marketing/app-store/<version>/metadata --dry-run`. After the preview and local checks pass, run the same command with `--wait` in place of `--dry-run`. This uploads and attaches the build without `--submit`; App Store review submission is a separate decision. Verify the new build's processing state and version in App Store Connect and record the remote build ID. Apply and verify app-info metadata, including the live [Nodex privacy policy](https://magrathean.uk/solutions/nodex/privacy/), if the upload command did not update it.

## Tag and record

1. When the maintainer has approved the tag, create it on the commit that was archived: `git tag -a v<version> <commit> -m "Nodex <version> (<build>)"`, then push that tag. If another build replaces this one before release, the tag must end on the commit of the build that ships.
2. Record the version, build number, commit and App Store Connect build ID in the release record, and put the release date in the heading of [the changelog](../../CHANGELOG.md).
3. Keep release evidence outside Git and record the reason for each skipped smoke check.
