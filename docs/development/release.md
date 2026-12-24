# Nodex release workflow

Use [the release smoke checklist](../../QA/ReleaseSmokeChecklist.md) as the acceptance record. Keep VM disks, imported keys, signed archives, IPA files, `.xctestrun` files, logs, test screenshots, and result bundles outside this repository. The only tracked screenshots are the framed images that `README.md` shows, in [`artifacts/screenshots`](../../artifacts/screenshots/README.md); raw captures, upload sets and preview videos stay outside, because each retake would stay in the history for good. Keep the set of each release, with its preview video, in the release record. The 2027.1.0 set and its video are at the tag: `git show v2027.1.0:marketing/app-store/previews/en-GB/iphone/Nodex.mp4 > <folder>/Nodex.mp4`. A passing simulator test does not establish physical-device or production-server behavior.

In this guide `<version>` is the `MARKETING_VERSION` in `Nodex.xcodeproj`, and the build number is `CURRENT_PROJECT_VERSION`. Each release has its own `marketing/app-store/<version>/metadata` directory; the maintainer approves its text, including What’s New and keywords, before it is uploaded. Leave the directories of earlier releases unchanged. Listing text that is corrected between releases waits in `marketing/app-store/next/metadata`; start the directory of the coming release from it. What’s New there holds only the approved closing paragraph; write what the release changes above it.

Nodex is free, and every feature is available without a subscription or in-app purchase.

## Verify before archiving

1. Check the version and build number in `Nodex.xcodeproj`, the shared schemes, and the matching `marketing/app-store/<version>/metadata` directory.
2. Run the SwiftPM suites with `QA/fast-checks.sh`, the Release simulator build, and the `Nodex Dev` UI suite on an iOS 27.2 simulator. [CONTRIBUTING.md](../../.github/CONTRIBUTING.md) has the `xcodebuild` command. Use the same package checkouts for resolution and builds, preserving the locked dependency versions. Use four compiler jobs and keep at most one simulator booted.
3. Run the opt-in live key, password, and sudo UI checks against four isolated Linux VMs, one guest at a time. The screenshot tour is a picture tool and does not count as one of them. Record each guest's OS/version, host-key trust decision, SSH result, UI action result, and the `nodex-smoke.service` `InvocationID` before and after restart. Use a password-protected sudo account for valid and invalid password checks. Keep credentials out of the repository and review any failed run before retrying.
4. Confirm a clean install and an upgrade both expose Docker and service actions and CSV export without purchase prompts. Confirm destructive actions still require their normal confirmation and operations still respect server capabilities. Complete physical-device, background-scheduling, and production-host checks separately, or list the exact blocker in the release record.
5. Compare the versions in [the third-party notices](../legal/third-party-notices.md) with `Nodex.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. The app carries that page and shows it in Settings > Third-Party Notices, so a wrong version ships with it. Its wording needs the owner's approval.
6. Commit the source and documentation changes on `main`. Then `git status --short` must print nothing: archive only from a clean checkout of that commit, and record the commit.

## Archive and upload

Confirm that the Release configuration uses automatic signing and an unused version/build number. Build an iOS device archive with the `Nodex` scheme and export an IPA using [`ExportOptions.plist`](../../ExportOptions.plist). Xcode applies distribution signing during the App Store export. Set `-archivePath` and `-exportPath` to locations outside the repository. Inspect the archive and exported IPA version, build number, bundle ID, entitlement set, and signing result before upload.

Keep the archive with the release evidence: it holds the build's dSYMs. The exported IPA carries their symbols, so that Apple can symbolicate the reports that it collects. The app's own crash reports go to `crash.magrathean.uk`, which needs the dSYMs separately. Upload them before the build goes to App Store Connect, with an access token of that server in `SENTRY_AUTH_TOKEN` (never in the repository or the release record):

```sh
scripts/upload-dsyms.sh nodex <external-archive>.xcarchive
```

Then compare: `dwarfdump --uuid <external-archive>.xcarchive/dSYMs/*.dSYM` prints the identifiers of the build, and the server must list each of them among the debug files of the project `nodex`. Record the result. An upload that was skipped or failed is an open item of the release, because the first crash report would have no readable frames.

If Xcode 27 cannot find an existing App Store profile during automatic export, check its active profile directory with `asc profiles local list`. For a verified matching profile and distribution certificate, create a temporary manual export-options plist outside the repository, install the profile only for the export, and remove that temporary installed copy afterward. Keep the source profile and signing material out of Git.

Validate the matching metadata directory with `asc metadata validate --dir marketing/app-store/<version>/metadata`, then preview the upload with `asc publish appstore --app 6759264620 --ipa <external-ipa> --version <version> --metadata-dir marketing/app-store/<version>/metadata --dry-run`. After the preview and local checks pass, run the same command with `--wait` in place of `--dry-run`. This uploads and attaches the build without `--submit`; App Store review submission is a separate decision. Verify the new build's processing state and version in App Store Connect and record the remote build ID. Apply and verify app-info metadata, including the live [Nodex privacy policy](https://magrathean.uk/solutions/nodex/privacy/), if the upload command did not update it.

## Tag and record

1. When the maintainer has approved the tag, create it on the commit that was archived: `git tag -a v<version> <commit> -m "Nodex <version> (<build>)"`, then push that tag. If another build replaces this one before release, the tag must end on the commit of the build that ships.
2. Record the version, build number, commit and App Store Connect build ID in the release record, and put the release date in the heading of [the changelog](../../CHANGELOG.md).
3. Keep release evidence outside Git and record the reason for each skipped smoke check.

## After release

The maintainer does these steps or names who does them, and notes the result in the release record.

1. On the page of the version in App Store Connect, choose the phased release for automatic updates, so that they reach people over seven days. Then release the approved version by hand. The App Store still offers the version to everybody who asks for it.
2. After one day and again after three days, look at the crash server and at crashes, ratings and reviews in App Store Connect. Compare with the version before. A low number of reports on the first day proves little, because few people have the update.
3. Pause the phased release at once if the app crashes at launch, loses or changes stored servers, credentials or history, sends a command twice or to the wrong server, or accepts a changed host key. One confirmed report is enough. Pause as well when App Store Connect shows a crash in more than 1 of 100 sessions.

A pause stops only the automatic updates, and only for up to 30 days in total. If the version does harm, remove the app from sale until the fix is out. This hides it from new users too, and it does not take the version off any device.

### Fix forward

An App Store version cannot be rolled back. The way back is a new version:

1. Branch from the tag of the live release, fix only the fault, and add a test that fails without the fix.
2. Use a higher version and an unused build number, and run the checks above, an update from the live version included.
3. Submit it and ask Apple for an expedited review, with the fault and its effect in one paragraph.

Do not submit older source under a new number. The live version may have changed the stored data, and nobody has tested whether older source opens it. 2027.1.0, for example, added columns to the metric history. If older source seems to be the only way, first open a store that the live version wrote with it, on a device, and check the servers, credentials and history.

### What the remote switch does

The switch described in [SECURITY.md](../../.github/SECURITY.md#telemetry) stops usage events and crash reports, for every version that reads it. The app reads it at launch and when it returns to the foreground. It cannot turn off a feature, stop a crash or withdraw a version, and with it closed the crash server learns nothing about the bad release. Who can change it, and how, is in the private operations notes.
