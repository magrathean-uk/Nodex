# Licensing and Third-Party Components

## Nodex source

Nodex source is proprietary software. The controlling terms are in
[`LICENSE`](./LICENSE). That file is the complete licence for first-party
repository material. Public availability of this repository does not grant a
right to copy, modify, redistribute, or use first-party material outside those
terms.

Copyright (c) 2026 Magrathean UK Ltd. All rights reserved.

The licence identifies the source-repository terms separately from the terms
that govern an App Store binary. For the published iOS application, see the
user-facing [Terms of Service](https://nodexapp.eu/terms/) and
[Privacy Policy](https://nodexapp.eu/privacy/).

## Third-party material in this checkout

Third-party licences continue to govern their respective components. Nothing
in the Nodex licence changes those terms. This inventory records evidence in
the reviewed checkout at commit `737a6973abce6f179e6c22332abd2394ca5d0b85`.
It is a source-inventory aid, not a substitute for notices required by a
distributed binary.

| Component | Checked evidence | Licence or notice location |
| --- | --- | --- |
| SwiftNIO SSH vendored snapshot | `Packages/swift-nio-ssh/`; the vendored manifest identifies SwiftNIO project authors. Source-recorded provenance: `magrathean-uk/Termex` commit `1ba40348a8ed6a642713c250329c2133ffab52c9` | Apache License 2.0 in [`Packages/swift-nio-ssh/LICENSE.txt`](./Packages/swift-nio-ssh/LICENSE.txt) |
| Swift DocC Plugin | Declared by `Packages/swift-nio-ssh/Package.swift`; no workspace lockfile pin is present in this checkout | Upstream terms are not bundled in this checkout |
| Swift Crypto | `Package.resolved` pin `3.15.1` | Apache License 2.0; retain applicable upstream notices |
| SwiftNIO | `Package.resolved` pin `2.99.0` | Apache License 2.0; retain applicable upstream notices |
| Swift Atomics | `Package.resolved` pin `1.3.0` | Apache License 2.0; retain applicable upstream notices |
| Swift Collections | `Package.resolved` pin `1.5.0` | Apache License 2.0; retain applicable upstream notices |
| Swift System | `Package.resolved` pin `1.6.4` | Apache License 2.0; retain applicable upstream notices |
| Swift ASN.1 | `Package.resolved` pin `1.4.0` | Apache License 2.0; retain applicable upstream notices |
| OpenBSD-derived bcrypt and Blowfish code | `Nodex/Services/SSH/Encryption/CBcrypt/` | Copyright, conditions, acknowledgement, and disclaimer notices are retained in `blf.c`, `blf.h`, and `bcrypt.c` |

`Packages/NodexCore` and `QA/LogicChecks` are first-party internal packages.
Apple system frameworks used by the app are governed by the applicable Apple
SDK agreement.

This product includes software developed by Niels Provos.

## Distribution checks

When distributing source or a binary, retain applicable third-party copyright
and licence notices, including notices bundled inside dependencies. Review the
exact lockfile and each shipped artefact for that release. The vendored NIOSSH
licence text is present in this checkout. The reviewed source does not contain
a complete assembled licence corpus for every resolved package. Release
packaging must therefore verify the notices included with the shipped artefact.

## Trade marks

See [`TRADEMARKS.md`](./TRADEMARKS.md). The first-party licence also contains
the controlling trade-mark language for Nodex and Magrathean names.

### Third-party trade marks

Linux is a registered trademark of Linus Torvalds. Docker is a trademark of Docker, Inc. Podman is a project of Red Hat, Inc. systemd is a project led by the systemd contributors. SSH and OpenSSH are projects of the OpenBSD project and others. tmux is a project by Nicholas Marriott and contributors. Apple, the Apple logo, iPhone, iPad, iOS, and Swift are trademarks of Apple Inc.

Nodex is **not affiliated with, endorsed by, sponsored by, or in any way officially connected to** any of these projects, companies, or rights holders. References to these names exist solely for descriptive interoperability. All trademarks remain the property of their respective owners.
