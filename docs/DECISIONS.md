# Decisions

What was decided, with the reason, so that nobody undoes something odd by accident. Code comments and tests refer to the numbers.

A new decision gets the next free number and goes under its subject with its date. If it replaces an older one, say so in both. Numbers that are missing here were about how the work was organised, or were replaced before a release. This page is public: write no machine, account, person or signing detail into it.

## Product and data

- **D21** (2026-11-25). The Home Screen and Lock Screen widget shows the results of the last background checks from a file in the App Group. It never opens an SSH connection itself, because a widget must not hold credentials.
- **D26** (2026-11-28). The demo server's detail screen saves no edits, so leaving demo mode deletes only the fixture. An edited row under the demo ID counts as a real server and stays.
- **D27** (2026-11-28), changed by **D130**. Leaving the server detail screen makes one decision about the credential: unchanged, save a complete and checked new one, or keep the old one. Saving field by field lost credentials. If a Keychain read fails for any reason other than "not found", the row stays.
- **D152** (2026-12-30). A bulk delete of SwiftData runs last, after the save of everything that can still fail (`bulkDelete` in `StorePersistence`). It removes the rows at once and does not wait for a save, so a failed clear of the history had said that nothing was cleared while the rows were gone.
- **D66** (2026-11-29). History keeps every sample of the newest 24 hours, then one per 5 minutes up to 7 days. The 7-day range was a shipped promise, and full resolution would load about 20,000 rows. A later change also keeps the peak of each 5 minutes, so spikes stay visible.
- **D124** (2026-12-02). Nodex is free. StoreKit, purchases and the paywall are gone, and every feature is available. Server capabilities, demo mode, App Lock and confirmations still limit actions. The widget file keeps its old access field so that older files still decode, and ignores its value.
- **D126** (2026-12-17). Anonymous usage events and crash reports are always on, without a setting. The only gate is a remote switch that fails closed. What may be in them is listed in [SECURITY.md](../.github/SECURITY.md#telemetry).
- **D129** (2026-12-23). Disk percentages are the capacity column of `df`, everywhere. Computing them again gave another number than the one the user reads on the server, because `df` leaves out reserved blocks. Rows stored earlier keep the old value.
- **D130** (2026-12-23), changes D27. The server settings save only when the user taps Save. A tab change or a half-typed password no longer replaces a working credential. The screen names what could not be saved.
- **D143** (2026-12-23). With App Lock on, Shortcuts and Siri list no names. Shortcuts that exist keep working.
- **D144** (2026-12-23). The public IP lookup is off for new servers, because it asks an outside service. Servers saved before keep their setting.

## Host keys and holds

A "hold" stops all automatic work for a server until the user acts.

- **D34** (2026-11-28). Every call to a server goes through one gate, which refuses a held server. Checks in each caller missed some. A late error from server A never stops server B, a retry ends when the user switches servers, and nothing is fetched while the app is inactive.
- **D35** (2026-11-28), narrowed by **D131**. Only an explicit tap (Connect, Retry, accepting the key) ends a host-key hold. Shortcuts and Auto-connect never do. The hold is checked again right before contact, and an answer that arrives after it is dropped. The gate's refusal has its own error type, so that it does not count as a new failure or cancel a Retry.
- **D36** (2026-11-28). A connection that was already opening when the hold was set may still reach the server: the key check refuses it and no credential is sent. What must hold is what the user sees: one prompt or alert per host, none for a held server, no result applied to a server that is held or no longer selected, and Connect and Retry act only on the server they were tapped for.
- **D37** (2026-11-29). Deleting a server ends its holds, and the connection test in the setup ends the hold on the host it tests. Otherwise a deleted server blocks its address for good. Retry is offered from the current state of the selected server.
- **D70** (2026-11-29). If the store refuses to delete a server, nothing else is torn down: the connection, the selection, the holds and the alert settings stay, and the user is told.
- **D74** (2026-11-30). The sign-in timeout stops while the user reads a trust prompt and starts afresh afterwards. Diagnostic lines are kept per connection, so one connect does not wipe another's. A stream that is stopped while its channel opens closes that channel at once.
- **D75** (2026-11-30). If a connect ends before the user answers its prompt, the prompt is withdrawn. That is not a rejection and sets no hold; an answer already given counts. The wait for an answer ends after 120 seconds, and a connect that nobody waits for any more is cancelled.
- **D90** (2026-11-30). A cancelled host-key check records nothing and cannot use the answer meant for another connection. A connect attempt that its last waiter cancelled cannot be joined; the next caller starts its own.
- **D131** (2026-12-23), narrows D35. An edit of a server's host or port ends its holds, because nobody has asked the new address yet.

## Sign-in and connections

- **D30** (2026-11-28). A general update of a server row never changes its credential references; only the credential commit does. A row captured before an `await` could bring back a deleted reference. A saved sudo password is overwritten only after the row was saved. A reconnect reads the server again before each attempt.
- **D31** (2026-11-28). Background and toggle writers change only their own fields, on the current row and by ID. Nobody saves a whole server that was read before an `await`.
- **D32** (2026-11-28). A changed host name or port clears the capabilities of the old host, so they are detected again.
- **D33** (2026-11-28). Import, connection and key library use one key parser. EC keys in PEM form are accepted.
- **D39** (2026-11-29). EC PEM keys are read only through CryptoKit. A decoder of our own could trap on damaged files and accept a key with the wrong curve. Keys that CryptoKit refuses are refused with a hint on how to convert them. A connection that closes before any credential was offered may be retried; after an offer it counts as a failed sign-in, and automatic retries stop.
- **D40** (2026-11-29). A rejected credential sets a hold until the user taps Connect or Retry or changes the credential, because every retry can count against an account lock. Any end of the connection between the offer and the answer is a rejection. The offer is tracked per socket. A user's rejection of a host key sets the hold at once, even if that connection has closed. The curve of a key is read where the format declares it, never searched for.
- **D42** (2026-11-29). The live network stream goes through the gate too, and stops on a rejected credential or key. When several addresses of a host are tried at once, each attempt has its own sign-in state.
- **D79** (2026-11-30), changed by **D81**. A web check follows a redirect only within the same host: to https on the same port, from http on port 80 to https on port 443, or on the same scheme and port. Following every redirect could call a public address healthy because a private one answered; following none would report ordinary http to https upgrades. Each hop is compared with the one before it.
- **D80** (2026-11-30). Capabilities found by the setup's connection test are saved only if host, port, user and credential are still the tested ones. A Shortcut's route to a container or service is armed only after the switch to its server.
- **D89** (2026-11-30). The setup's sign-in test uses a connection of its own that is never pooled. On a pooled one, which is already signed in, a wrong password passed the test.
- **D93** (2026-11-30). An attempt that was replaced or cancelled closes its channel and never publishes it. Its replacement starts with fresh sign-in state.
- **D94** (2026-11-30). Two callers that wait for the same successful attempt share its connection; the second must not close it. The same number covers the temperature fallback below.
- **D97** (2026-11-30). A waiter shares the published connection only while no newer attempt is running. Otherwise it could return a closed channel as a success.
- **D132** (2026-12-23), extends D39 and D40. A sign-in that gets no answer after the credential went out is not repeated by itself, because the server may be asking somebody to approve it.
- **D147** (2026-12-23), extends D40. A sign-in that something automatic tried and the server refused or did not answer is remembered for the address and credential, also after a restart and without alerts on. Background checks and the Fleet Board share this memory; the user's own connection or another address or credential ends it. A connection that was lost after the credential went out counts only the second time in a row. If a new address was saved without its new credential, nothing connects by itself.
- **D149** (2026-12-23). When Overview opens, Nodex reads every other saved server once, if Auto-connect is on: at most every two minutes for each server, one read-only command with the user's own rights, never in demo mode, in the background or behind the App Lock. A refresh by the user always asks, except a server whose sign-in was refused.
- **D133** (2026-12-23). RSA keys sign in with SHA-2 only, without a switch for older servers: OpenSSH has refused SHA-1 by default since 8.8. A server is asked first for the type of host key that is already trusted, or another key added beside it would look like a changed one. An SHA-1 signature of the host key is accepted only where the server offers nothing better. AES-CTR is offered only with encrypt-then-MAC, for servers without AES-GCM, and strict key exchange is announced against packets removed on the way (Terrapin).
- **D134** (2026-12-23). While the app is in front a lost connection is opened again without end: ten quick attempts, then one about every five minutes, and at once when a network comes back. The phase of the whole app decides when monitoring stops, not that of one window. An attempt that is running when the app goes to the background gets the 45 seconds of an open session, so that a sign-in can be approved in another app.
- **D135** (2026-12-23). Accounts with fish, csh or tcsh hand over to `/bin/sh`; every other shell stays. A server that opens no shell within 15 seconds counts as a dead connection, and the waiting command as not sent.

## Commands, sudo and confirmations

- **D43** (2026-11-29). Numbers and text from a server are parsed without traps: control sequences are removed first, conversions never trap, and sums saturate.
- **D46** (2026-11-29), completed by **D137**. Only a command that is marked read-only may be sent again. Capability detection and the support bundle are not read-only, because they create something on the server, and neither is anything with sudo in it. A command that was sent and lost its answer has an "unknown outcome"; one that was still waiting is "not sent". Reboot and shutdown report "initiated" only when the command was sent and the connection then dropped.
- **D47** (2026-11-29), changed by **D136**. One policy in NodexCore decides which actions ask first and writes the text, with the server and the target named. Power actions, stop, disable, container stop and restart, and Clear History ask. Start, enable and read actions stay one tap.
- **D48** (2026-11-29). "Sent" means that the write of the command was confirmed. If the write was not confirmed or Nodex closed the shell itself, the outcome is unknown. No command with sudo is ever repeated, whatever its caller says. A Stop during the start of the network stream leaves no hidden monitor.
- **D51** (2026-11-29). A snippet's mode decides how it reaches tmux: "insert only" types it without Enter, and "confirm" asks first, naming the server and the command.
- **D52** (2026-11-29), completed by **D54** and **D76**. A wrong sudo password is reported as such, quickly, and is not kept. The store saves a server row before it deletes what the row no longer uses, and a failed save is shown.
- **D54** (2026-11-29). See D52: the same fixes, finished in a second round.
- **D55** (2026-11-29). An action takes the server that its confirmation named, and refuses if another server is active when it starts or right before it sends. Checking only in the dialog let a Shortcut redirect a reboot.
- **D61** (2026-11-29), completed by **D138**. Sends to tmux run one at a time. Interleaved sends let the Enter of one submit the text of another.
- **D62** (2026-11-29). A queued tmux send belongs to the server that was active when it was asked for, and sends nothing if another is active at its turn.
- **D76** (2026-11-30). The sudo password travels as one line of terminal input, read by `head` and passed to `sudo -S`, never as an argument. Terminal echo is off, and the input is removed from captured output.
- **D78** (2026-11-30). Whether sudo refused the password is decided on the output before that removal, because a short password also removes letters from sudo's own message.
- **D87** (2026-11-30). Service actions are bound to the confirmed server in the same way as D55. The active server is read once, compared with the confirmed one, and used for the send. The process kill had no button and is gone.
- **D136** (2026-12-23), changes D47. Restarting a service asks as well. Stop, restart and disable warn when the service carries the SSH connection or the network. A container is never removed by force: it has to be stopped first.
- **D137** (2026-12-23), completes D46 and D52. Reads of root's journal send the saved sudo password as input, because sudo keeps its ticket per terminal. A password that sudo refused is remembered as a hash in memory, across connections, and only the user can send it again by typing it: repeated attempts can lock the account. Password steps on one server run one after another. Clearing or replacing the password also drops sudo's tickets.
- **D148** (2026-12-23). One service, container or power action runs on a server at a time. A further one is refused with the name of the running one, because in a queue it could run minutes after the confirmation.
- **D138** (2026-12-23), completes D61. Text for tmux is terminal input and not an argument, because an argument shows in the process list. It is one line of at most 4,000 bytes, pasted together with its Enter. After "insert only" the next send clears the line first.

## Keys, secrets and stored data

- **D60** (2026-11-29). Redaction runs its original patterns first and a separate pass for environment-style names after them, without backtracking, so that a long line cannot stall it. It protects local diagnostics; it is no licence to log secrets.
- **D64** (2026-11-29). A key file must declare exactly one key and between 1 and 1,024 bcrypt rounds. Sizes of EC and RSA numbers are checked before any work is done on them, because a crafted file could freeze the import.
- **D65** (2026-11-29). A key file larger than 64 KB is not read.
- **D68** (2026-11-29). Averages in History are weighted by time, because thinned samples stand for longer periods. Every write to a store runs in a short-lived context: undoing a failed save in the shared one threw away unrelated changes. A removed host key and its audit entry are saved together.
- **D83** (2026-11-30). A test result in the setup counts only if the details at its end are those at its start.
- **D139** (2026-12-23). A key file is read once, up to 64 KB, and checked off the main thread. At launch, passwords and keys that no saved server or key can reach are deleted from the Keychain, except while an unreadable store is kept beside the current one: its servers may come back.
- **D145** (2026-12-23). The code for SSH agent forwarding is gone; nothing ever switched it on, and Git keeps it. The stored columns `hasLsblkJSON`, `hasIPJSON` and `lastConnectedAt` have no use any more. They stay until the next schema version, because removing them needs a migration.

## Temperatures

- **D94**, second part (2026-11-30). A host that reports its CPU temperature only through lm-sensors shows it: the slow poll asks for it when the ordinary reading has none.
- **D98** (2026-11-30). Once lm-sensors supplied the CPU temperature it is the source for that connection and is read again in every slow poll.
- **D99** (2026-11-30), completed by **D101**. A reading counts as the CPU's only if its device or label says so, and a GPU label excludes it. An NVMe drive was once shown as the CPU. "Unknown" is better than a wrong number.

## Background checks and widget

- **D84** (2026-11-30). After a notification was posted, its state is saved only if no newer evaluation has changed that finding meanwhile. An update that changes nothing saves nothing.
- **D85** (2026-11-30). An evaluation counts as newer only if it changed what is firing. Otherwise a foreground check that sees the same fault would block the recovery.
- **D104** (2026-11-30). The widget file holds a server ID, the time of the check, a coarse status and whether the check was partial: no names, hosts, credentials or output. The app is its only writer and replaces it in one step. A row is out of date after 60 minutes. Its access states ended with D124.
- **D105** (2026-11-30). A rule without a reading is reported as skipped, never as passed, so a partly checked server never shows "all clear".
- **D107** (2026-12-01). A widget file that is present but unreadable, or from a newer version, is replaced by the next write, also when that write has no rows.
- **D110** (2026-12-01). The writer refuses a row that is older than the stored one or than the moment the server was removed or switched off.
- **D112** (2026-12-01). A list of failed services counts only if `systemctl` finished without an error, and it is read in full width, because shortened names hid failures. A foreground check without a service list leaves service alerts alone.
- **D140** (2026-12-23). Silence at a private address raises no alert unless the user switched "Alert When Silent" on, because the phone is often on another network. An open port without an SSH greeting counts as an outage, one that closes at once does not: `sshd` does that while too many others are signing in.
- **D141** (2026-12-23). A change of a health rule clears its stored alert without a word. Only a measurement may announce a recovery.
- **D142** (2026-12-23). Nodex reads half as often in Low Power Mode or at serious heat and a third as often at critical heat, but at least every 120 seconds unless the user chose a longer interval. A reading is live for at least 5 seconds beyond the interval and stale from twice that limit.

## Checks and releases

- **D5** (2026-11-25). Tags are annotated, `vX.Y.Z`, on the commit that shipped. The older tags `release-2026-*`, `v0.9`, `v1.1.0` and `v1.5` stay. There are no GitHub Releases (**D2**). 6.1.2 is the exception (2026-12-24): it has no tag and gets none. The commit that was uploaded is not known, because the release guide, as late as 2027.1.0, uploaded before it committed and had no step for a tag. A tag on a guessed commit would pass off other source as the shipped one.
- **D19** (2026-11-25). Releases go straight to App Store Connect, without TestFlight.
- **D22** (2026-11-25), changed by **D25**. Run one build or test at a time, with four compiler jobs.
- **D24** (2026-11-27). There is no hosted CI except GitHub's code scanning (`.github/workflows/codeql.yml`), which replaced GitHub's own setup on 24 December 2026, because that one could not open packages for Swift 6.4. The checks run locally with `QA/fast-checks.sh`.
- **D25** (2026-11-28), changed by **D153**. A change runs the tests that cover it; the full set runs once per release. A substantive change gets one fresh review. Changes to host keys, sign-in, credentials or stored data get an independent reviewer.
- **D38** (2026-11-29). `QA/SSHRuntimeChecks` compiles the real key parser and sign-in code against the vendored SSH package, which `LogicChecks` cannot link.
- **D102** (2026-11-30). New app files must be added to the Xcode project. A release candidate passed every suite and did not build because two files were missing from it.
- **D120** (2026-12-01). Terminal control sequences that Fedora's shell adds are removed from command output before parsing. They had emptied the list of services.
- **D125** (2026-12-16). The listing text, screenshots and submission need the maintainer's approval before anything goes to Apple.
- **D128** (2026-12-20). 2027.1.0 shipped as build 7. It replaced the approved builds 5 and 6, so the tag `v2027.1.0` was moved to the commit of build 7.
- **D146** (2026-12-23). Only the images that the README shows are tracked. The store sets, the preview video and the old icon exports are kept by the tag `v2027.1.0`, so that tag must never be deleted or moved.
- **D150** (2026-12-26). Dependencies and toolchains follow the newest stable release, major versions included, never a beta or release candidate. The vendored `swift-nio-ssh` manifest uses tools version 6.4 but keeps the Swift 5 language mode, because moving its sources to Swift 6 is a change of code, not of a version. Its rebase from the fork at 0.3.5 onto Apple's releases is a separate job.
- **D151** (2026-12-26). RSA signatures go through Apple's Security framework and AES-CTR through CommonCrypto, both in `Packages/SSHPlatformCrypto`, so that the app no longer compiles BoringSSL. The package keeps BoringSSL's rules for a public key, because Security takes an even or a very long exponent. It counts the high half of the AES counter itself, because CommonCrypto drops the carry after 64 bits. Security cannot use an RSA key of more than 8192 bits, where BoringSSL went up to 16384: such a key is refused with a message that names the limit, and a server that presents such a host key cannot be reached; the error names the limit too, instead of calling the signature wrong. The lower limit is 2041 bits, a modulus of 256 bytes, because some programs made "2048-bit" keys that lack a few bits. A key file whose coefficient belongs to the primes in the other order signs as well, as it did with BoringSSL.
- **D153** (2026-12-30), changes **D25**. The full set runs once before each merge and not only once per release: ten logic tests had failed on `main` without anybody seeing it. The tests were trimmed from 2,188 to about 1,820, because many repeated each other, checked a test helper or read source as text. A test has to notice a fault that no other test notices; the rules are in [AGENTS.md](../AGENTS.md). `LogicChecks` keeps the programs that it compiles, because the compiler took nine tenths of its time.
