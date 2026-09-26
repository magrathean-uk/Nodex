# License — Nodex

## This Project

Nodex is **proprietary software** owned by Magrathean UK Ltd.

> See [`LICENSE`](./LICENSE) for the full proprietary licence text.
> Copyright © 2026 Magrathean UK Ltd. All rights reserved.

This file (`license.md`) is the **third-party notice and component inventory** for Nodex. It does not grant any licence to the Nodex source itself; the Nodex source is governed exclusively by [`LICENSE`](./LICENSE).

---

## Third-Party Dependencies

The app uses the following Swift packages. Versions are recorded in the Xcode
workspace's `Package.resolved`; the custom SSH fork is checked into the repository.

| Component | Source | Licence |
| --- | --- | --- |
| SwiftNIO SSH (custom fork) | `Packages/swift-nio-ssh/`; provenance in `README.md` | Apache 2.0; see its `LICENSE.txt` |
| Swift Crypto | `apple/swift-crypto` | Apache 2.0; includes separate notices for bundled cryptographic code |
| SwiftNIO | `apple/swift-nio` | Apache 2.0 |
| Swift Atomics | `apple/swift-atomics` | Apache 2.0 |
| Swift Collections | `apple/swift-collections` | Apache 2.0 |
| Swift System | `apple/swift-system` | Apache 2.0 |
| Swift ASN.1 | `apple/swift-asn1` | Apache 2.0 |

The app also includes OpenBSD-derived bcrypt and Blowfish code in
`Nodex/Services/SSH/Encryption/CBcrypt/`. Retain the copyright, permission,
acknowledgement, and disclaimer notices in those source files. This product
includes software developed by Niels Provos.

`Packages/NodexCore` and `QA/LogicChecks` are first-party internal packages.
Apple system frameworks (SwiftUI, Foundation, etc.) are governed by Apple's SDK
licence agreement.

---

## License Obligations Summary

Preserve each dependency's licence and notices, including notices for code
bundled within dependencies, when redistributing source or binaries. This
inventory does not replace those component-specific terms.
