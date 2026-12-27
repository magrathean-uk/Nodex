# Changelog

Nodex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept
with the release metadata, not here.

## Unreleased

- **Background checks:** up to eight servers at once; a server at a home or VPN address is no longer reported as
  unreachable from another network, and an SSH port that is open but silent is. A rejected sign-in or a changed host
  key is reported once and pauses further sign-ins until you connect. Alerts found while notifications are off are sent
  once they are allowed again. The new Background Checks list, which a widget tap opens, names every server with its
  last findings and check time.
- **Health rules** can be added, edited, switched off and deleted, with your own thresholds, services, containers, ports
  and web addresses. They cover any failed service, and containers that stop, disappear or fail their health check.
- **Overview** reads every other saved server once when it opens and when you refresh, if Auto-connect is on. The Fleet
  Board shows the highest value and age for each one, or why it could not be read, and a tap opens the server. The page
  is shorter, shows how long the server has been up, and offers sudo only until you decline.
  A sign-in that a server refused or did not answer is not tried again until you connect or change the credential.
- **Server settings** save with Save and Cancel, so a half-typed password or address no longer replaces a working one.
  A corrected credential connects again by itself, and the screen names what could not be saved. If a new address was
  saved without its new password or key, nothing connects on its own.
- **Staying connected:** Nodex keeps trying while it is open and at once when the network returns, and says why it is not
  connected. Readings from before an absence are no longer averaged into the current ones, and closing one iPad window
  no longer stops the others. After Power Off it disconnects.
- **Actions:** restarting a service asks first, and stopping the SSH or network service warns that you can lose access.
  A lost answer reads "Outcome unknown" instead of "Failed", also after a slow restart. The sudo prompt says why it
  asks, root logins are never asked, and a password that the server refused is not sent again by itself. A running
  action stays visible after its page is closed, and a second one on the same server is refused until it has ended.
  Sudo actions no longer time out every second time on current Debian and Ubuntu servers, and what a server offers is
  found there also when sudo asks for no password.
- **Containers:** root's Podman containers and containers behind a sudo password can be listed and managed. Remove no
  longer deletes a container that has started again, statistics that could not be read are no longer shown as 0, and
  only dead, restarting and unhealthy containers count as a problem.
- **Services:** a stopped or disabled service stays in the list and can be started again, installed services that are not
  loaded are listed too, and an open service page belongs to its server. The activity timeline keeps restarts, crashes
  and your own actions beside a busy log.
- **Connections:** accounts that use fish, csh or tcsh work. A connection that has gone silent is noticed within seconds.
  Monitoring no longer stops after hours of unbroken use, and a network drive that does not answer no longer holds up
  the other readings.
- **Sign-in and host keys:** errors name their cause, including a second sign-in step that Nodex does not support. After
  a sign-in that got no answer the credential is not sent again by itself, a trusted server still connects when the
  storage is full, and RSA keys no longer sign with SHA-1, so servers older than OpenSSH 7.2 need an Ed25519 key.
- **SSH library:** servers whose only host key is RSA, and servers without AES-GCM, can be reached. Strict
  key exchange protects against packets removed on the way. A protocol error closes the connection at once, and
  commands that start while the keys are renewed wait and run.
- **SSH keys** can be created, pasted and added during the first setup, and their public key copied. An encrypted key no
  longer freezes the app. Items saved by the first versions of Nodex can no longer be read while the device is locked,
  and passwords and keys that belong to no server are removed at launch.
- **Adding a server** accepts IPv6 addresses, `host:port`, `user@host:port` and `ssh://` links, and distributions that
  Nodex does not list. SSH config import reads `Host *`, quoted values and `%h`, says what it leaves out and never
  guesses a port or a user name.
- **Readings:** Overview, History, Health Rules and alerts show the same CPU, memory and disk figures, and disk
  percentages match `df`. Virtual machines no longer raise a false CPU alert. Each detail names its server and the age
  of the reading, and gaps are shown as gaps.
- **History:** the 7-day chart and its CSV keep short peaks. Clear History and a failed replacement of saved data no
  longer lose anything.
- **Alerts:** a snooze lasts for the whole time and can be seen and cleared, an acknowledgement ends when the service
  recovers, and the all-clear appears only when the check saw everything.
- **tmux workspace:** what you send no longer appears in the server's process list or shell history, a failed send keeps
  the command, and snippets can be edited.
- **Tools:** Uptime Checks can be set up for each server and no longer call an expired certificate up. A log search
  covers the whole chosen window. Security & Updates counts failed logins once and downloads no package lists.
  Discovery lists Podman containers. Integrations shows Netdata metrics.
- **Network:** addresses appear on Alpine and older Linux versions, live rates no longer jump after a stall, and the
  public IP lookup is off for new servers.
- **Shortcuts** wait for the connection, ask which service or container you mean, and say why one did not run. Siri and
  the pickers learn about renamed servers, and list no names while App Lock is on.
- **Also:** turning App Lock off asks for Face ID, Touch ID or the passcode. Nodex reads less often in Low Power Mode and
  on a hot device. Settings shows the third-party notices without a network. The app icon is no longer cropped.
  A rare freeze after opening the app is gone.
- **Support bundles and reports:** the journal is left out unless you add it, recognised secrets are masked, SSH user
  names no longer appear in diagnostics, and shared files are removed at the next launch.

## 2027.1.0 (build 7), 20 December 2026

- Build 7 replaces approved build 6 and adds two things: Services counts and filters only units with a live
  process as running, so a finished one-shot (systemd `active (exited)`) shows as Exited instead of Running;
  and the listing gains an iPhone app preview video (`marketing/app-store/previews/en-GB/iphone` at the tag `v2027.1.0`).

- Crash reports go to Magrathean's own crash server (sentry-cocoa sending to a self-hosted GlitchTip) with
  no user, install or device identifier and no IP address. Crash reports and usage counts are always on and
  anonymous; there is no setting for them, and only Magrathean's remote switch can stop all uploads.
  Anonymous usage counts go to Magrathean's own statistics server (Umami), never hostnames, addresses, users
  or service names. `.github/SECURITY.md` lists everything that is sent.
- Redesigned for iOS 27. Every screen uses native inset grouped lists, navigation-bar titles and toolbars,
  system glass and bordered buttons, segmented and menu pickers, toggles, steppers and disclosure rows,
  navigation-bar search, system sheets, empty states, gauges and Swift Charts.
- Colours and type follow the system: semantic colours and Dynamic Type text styles, keeping only the brand
  accent.
- Server and service details open through value-based navigation, so each detail is built only when it is
  opened.
- New App Store screenshots for iPhone 6.9-inch and iPad 13-inch are in `artifacts/appstore-screens-2027.1.0` at the
  tag `v2027.1.0`.
- Build 6 adds the December 2026 review fixes (#26, #32 to #64): Overview leads with current readings,
  fleet coverage and urgent exceptions; missing or cached readings are never shown as zero; History keeps
  spikes and gaps, copes with sparse data and confirms CSV exports; setup, host-key confirmation and
  reconnect share one flow; Settings separates global and per-server options and groups its tools; widgets
  cover unchecked servers and reload less; routine refreshes do less work; and the unused process list,
  disk chart and forwarding Settings stubs are retired. iOS 27 design details, and the custom looks kept,
  are in `docs/ios27-check.md`.

## 2026.12.0 (build 4)

- Moved to calendar versioning.
- SSH connections prefer a hybrid post-quantum key exchange (ML-KEM-768 with X25519) when the server supports
  it, and a failed key exchange closes the connection.
- Background checks no longer clear a service alert because a long service name was shortened or the service
  list had not loaded.
- Service output stays readable when Fedora's shell adds its own control sequences.
