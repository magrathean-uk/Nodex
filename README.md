<p align="center">
  <img src=".github/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Nodex</h1>

<p align="center">Monitor Linux servers from an iPhone or iPad over direct SSH, with nothing installed on the host.</p>

<p align="center">
  <a href="https://apps.apple.com/app/id6759264620">App Store</a> ·
  <a href="https://magrathean.uk/solutions/nodex/">Website</a> ·
  <a href="https://github.com/magrathean-uk/Nodex/tree/main/docs">Documentation</a> ·
  <a href="https://magrathean.uk/solutions/nodex/privacy/">Privacy</a>
</p>

- Native **iOS** app in Swift and SwiftUI. Requires iOS or iPadOS 26.
- **Agentless**: it reads metrics, services, logs and container state by running SSH commands on the host.
- Server settings and credentials stay on the device; credentials sit in the Keychain.
- Free, with every feature available and no subscription or in-app purchase.
- Sends anonymous usage events (the next day at the earliest) and crash reports to Magrathean's own servers.
  They are always on, behind a remote switch, and hold no server names, addresses, user names or command
  output. [SECURITY.md](.github/SECURITY.md#telemetry) lists what is sent.

## Documentation

The [documentation index](docs/index.md) links the architecture notes, release workflow
and legal notices. [Repository layout and local checks](docs/repository-layout.md) covers
the source map, remote host requirements and authorised use. Rules for contributors are in
[AGENTS.md](AGENTS.md); the development workflow is in
[.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) and support in
[.github/SUPPORT.md](.github/SUPPORT.md).

## Build and test

From the repository root, with Xcode 27:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
swift test --package-path QA/SSHRuntimeChecks
```

`QA/fast-checks.sh` runs the repository guards and all three suites. The app build command is in
[.github/CONTRIBUTING.md](.github/CONTRIBUTING.md#simulator-build).

## Features

- Password or imported private-key authentication.
- SSH host-key check before authentication; unknown keys need an explicit trust decision and a changed key blocks the connection.
- Overview metrics, network data, services, service logs, alerts and metric history.
- Docker and Podman detection, with container status, images, logs, events and guarded actions.
- Service actions: stopping, restarting or disabling a service asks for confirmation first; starting or enabling one runs at once.
- CSV export of the metric history.
- Sudo-backed operations through a separate PTY password step; passwords never appear in command text.
- Background health checks and local notifications when enabled.

## Screenshots

<p>
  <img src="artifacts/appstore-screens-2027.1.0/asc_out/_framed/iphone/01-overview_framed.png" width="200" alt="Server overview">
  <img src="artifacts/appstore-screens-2027.1.0/asc_out/_framed/iphone/04-services_framed.png" width="200" alt="Services">
  <img src="artifacts/appstore-screens-2027.1.0/asc_out/_framed/iphone/03-docker_framed.png" width="200" alt="Docker containers">
</p>

More are in [artifacts/appstore-screens-2027.1.0](artifacts/appstore-screens-2027.1.0/asc_out/_framed).

## Security

Report vulnerabilities privately; see [SECURITY.md](.github/SECURITY.md).

## Licence

[MIT](LICENSE). Third-party licences are listed in [NOTICE](NOTICE). Connect only to
systems you own or are authorised to access; see the
[terms of use](https://magrathean.uk/solutions/nodex/terms/).

## Credits

Built by [Magrathean UK](https://magrathean.uk). SSH is built on a modified copy of
[SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) (Apache-2.0).
