# Current state

The state of the project and what is open. The reasons behind it are in [DECISIONS.md](DECISIONS.md), and the project rules are in [AGENTS.md](../AGENTS.md). Rewrite the sections in place when the state changes; Git keeps the history. This page is public, so it names no machine, account or person.

## Release

2027.1.0 (build 7) has been live in the App Store since 20 December 2026. The tag `v2027.1.0` is on its commit. Changes on `main` after that tag have not shipped. No release is in progress.

The listing text of 2027.1.0 is in `marketing/app-store/2027.1.0/metadata`. Its screenshots and preview video are at the tag. Corrections made since then, for the service confirmations, container images, the metrics in History and the keywords, wait in `marketing/app-store/next`, with the approved sentences on usage counts and crash reports for What's New and the description. The live listing still has the old wording, so the next version starts from that folder.

What's New of 2027.1.0 went live with "Your data, features and pricing are unchanged." That release began to send usage counts and crash reports, so the text for the next version says it.

6.1.2 has no tag and gets none, because the commit that was uploaded is not known (**D5** in [DECISIONS.md](DECISIONS.md)).

## Open

- The screenshots and the preview video show a warning about missing sudo that the demo no longer has. Take new ones with the next release.

## Good to know

- There is no hosted CI except the code scanning, and nothing deploys on a push. The checks run on a Mac with `QA/fast-checks.sh`; the `Nodex Dev` UI suite runs once per release candidate.
- Live checks use disposable Linux machines with systemd, sshd, a sudo password and a `nodex-smoke.service`. Fedora in a container refuses the sign-in, because PAM fails there; use a virtual machine.
- A check that passes in the app does not prove that a command arrived. Count the sends on the server, and compare the `InvocationID` of the service before and after a restart.
- Read the state of a version in App Store Connect before you plan a release. A note here can be out of date.
