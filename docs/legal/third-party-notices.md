# Third-party notices

The required attribution for third-party material Nodex ships is in
[NOTICE](../../NOTICE). This page adds the fuller dependency inventory, reviewed at commit
`737a6973abce6f179e6c22332abd2394ca5d0b85` — re-check it against the current commit before
a release.

| Component | Evidence | Licence or notice location |
| --- | --- | --- |
| SwiftNIO SSH (vendored snapshot) | `Packages/swift-nio-ssh/`; sourced from `magrathean-uk/Termex` commit `1ba40348a8ed6a642713c250329c2133ffab52c9` | Apache License 2.0 in `Packages/swift-nio-ssh/LICENSE.txt` |
| Swift DocC Plugin | Declared by `Packages/swift-nio-ssh/Package.swift`; no workspace lockfile pin in this checkout | Upstream terms are not bundled in this checkout — confirm before distribution |
| Swift Crypto | `Package.resolved` pin `3.15.1` | Apache License 2.0; retain applicable upstream notices |
| SwiftNIO | `Package.resolved` pin `2.99.0` | Apache License 2.0; retain applicable upstream notices |
| Swift Atomics | `Package.resolved` pin `1.3.0` | Apache License 2.0; retain applicable upstream notices |
| Swift Collections | `Package.resolved` pin `1.5.0` | Apache License 2.0; retain applicable upstream notices |
| Swift System | `Package.resolved` pin `1.6.4` | Apache License 2.0; retain applicable upstream notices |
| Swift ASN.1 | `Package.resolved` pin `1.4.0` | Apache License 2.0; retain applicable upstream notices |
| OpenBSD-derived bcrypt and Blowfish code | `Nodex/Services/SSH/Encryption/CBcrypt/` | Copyright, conditions, acknowledgement and disclaimer notices retained in `blf.c`, `blf.h` and `bcrypt.c` |

`Packages/NodexCore/` and `QA/LogicChecks/` are first-party internal packages. Apple
system frameworks used by the app are governed by the applicable Apple SDK agreement.

This is a source-inventory aid, not a substitute for the notices a distributed binary
requires. Before shipping a release, verify the exact lockfile and the notices bundled
with the shipped artefact — the reviewed source here does not contain a complete
assembled licence corpus for every resolved package.
