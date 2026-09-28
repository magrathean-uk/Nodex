# Third-party notices

This page lists the third-party components in Nodex, their licences and the upstream
notices that must accompany a distributed copy.

The short attribution is in [NOTICE](../../NOTICE). This inventory was reviewed on
28 September 2026 against commit `248f1c572edea30ddcb197a8e22a2bda147d24a2` and the app's
`Nodex.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. Re-check it
against the current commit and lockfile before a release.

## Swift packages

Versions are the pins in the app's `Package.resolved`. Licences and copyright holders are
taken from each release's `LICENSE.txt` and source file headers.

| Component | Version | Licence (SPDX) | Copyright holder | Source |
| --- | --- | --- | --- | --- |
| SwiftNIO | 2.103.0 | Apache-2.0 | Apple Inc. and the SwiftNIO project authors | <https://github.com/apple/swift-nio> |
| Swift Crypto (`Crypto`, `_CryptoExtras`) | 3.15.1 | Apache-2.0 | Apple Inc. and the SwiftCrypto project authors | <https://github.com/apple/swift-crypto> |
| BoringSSL, bundled in Swift Crypto as `CCryptoBoringSSL` | revision `0226f30467f540a3f62ef48d453f93927da199b6` | Apache-2.0 | The OpenSSL Project Authors; The BoringSSL Authors; others named in individual file headers (including Oracle, Intel, Amazon and Arm); the fiat-crypto authors for `third_party/fiat` | <https://boringssl.googlesource.com/boringssl> |
| Swift ASN.1 | 1.7.3 | Apache-2.0 | Apple Inc. and the SwiftASN1 project authors | <https://github.com/apple/swift-asn1> |
| Swift Atomics | 1.3.1 | Apache-2.0 WITH Swift-exception | Apple Inc. and the Swift project authors | <https://github.com/apple/swift-atomics> |
| Swift Collections | 1.7.1 | Apache-2.0 WITH Swift-exception | Apple Inc. and the Swift project authors | <https://github.com/apple/swift-collections> |
| Swift System | 1.8.1 | Apache-2.0 WITH Swift-exception | Apple Inc. and the Swift System project authors | <https://github.com/apple/swift-system> |

The BoringSSL revision is the one recorded in Swift Crypto 3.15.1
(`Sources/CCryptoBoringSSL/hash.txt`). Its source files carry Apache-2.0 headers naming The
OpenSSL Project Authors, The BoringSSL Authors and other contributors (among them Oracle and/or
its affiliates, Intel Corporation, Amazon.com, Inc. or its affiliates and Arm Ltd.). Some
generated assembly files carry no header. The `third_party/fiat` files carry no header; BoringSSL's
`third_party/fiat/LICENSE` at that revision licenses them under Apache-2.0,
"Copyright 2015-2020 the fiat-crypto authors".

`Packages/swift-nio-ssh/Package.swift` also declares the Swift DocC Plugin. No target uses
it and the app's `Package.resolved` does not pin it, so it is not built into the app.

## Vendored SwiftNIO SSH

`Packages/swift-nio-ssh/` is a modified copy of SwiftNIO SSH, licensed under Apache-2.0
(`Packages/swift-nio-ssh/LICENSE.txt`). The copyright holder named in its file headers is
Apple Inc. and the SwiftNIO project authors.

- Base: tag `0.3.5` (commit `791437a67f5394b13060314c778c0f63124803b1`) of
  <https://github.com/Joannis/swift-nio-ssh>, a fork of <https://github.com/apple/swift-nio-ssh>
  that diverged from Apple's repository at commit
  `b0591e4c4c41b43bed410a06b860efc81417d015` (21 April 2022). Nodex took the copy from
  `magrathean-uk/Termex` commit `1ba40348a8ed6a642713c250329c2133ffab52c9`.
- Neither the fork at `0.3.5` nor Apple's repository contains a `NOTICE` file.
- The copy omits the fork's documentation, scripts, CI files and most tests.

MAGRATHEAN UK LTD ("Magrathean") changed the files below. Each one carries a
"Modified by" line, with the date and a short description, directly after its licence
header.

| File | Change |
| --- | --- |
| `Package.swift` | Minimum SwiftNIO version raised to 2.103.0 |
| `Sources/NIOSSH/SSHMessages.swift` | `auth-agent@openssh.com` channel type added |
| `Sources/NIOSSH/Child Channels/SSHChannelType.swift` | `auth-agent@openssh.com` channel type added for SSH agent forwarding |
| `Sources/NIOSSHServer/main.swift` | Example server rejects `auth-agent@openssh.com` channels |
| `Sources/NIOSSH/Keys And Signatures/NIOSSHSignature.swift` | ECDSA signatures whose `r` or `s` value exceeds the curve point size are rejected (GHSA-998x-vgvp-xwpc) |
| `Tests/NIOSSHTests/NIOSSHSignatureTests.swift` | Added from Apple's swift-nio-ssh 0.14.1, with one comment reworded |

## Other third-party code

| Component | Location | Licence and notices |
| --- | --- | --- |
| OpenBSD-derived Blowfish code | `Nodex/Services/SSH/Encryption/CBcrypt/blf.c`, `blf.h` | BSD-style licence, Copyright 1997 Niels Provos, with the acknowledgement "This product includes software developed by Niels Provos." The notices are retained in both files. |
| OpenBSD-derived bcrypt code | `Nodex/Services/SSH/Encryption/CBcrypt/bcrypt.c` | ISC licence, Copyright (c) 2014 Ted Unangst and Copyright (c) 1997 Niels Provos. The notice is retained in the file. |
| OpenBSD-derived bcrypt PBKDF code | `Nodex/Services/SSH/Encryption/CBcrypt/bcrypt-kdf.c` | ISC licence, Copyright (c) 2013 Ted Unangst. It is OpenBSD's `lib/libutil/bcrypt_pbkdf.c`; the Citadel copy it came from had dropped the notice, which is restored in the file. |
| bcrypt definitions | `Nodex/Services/SSH/Encryption/CBcrypt/bcrypt.h` | Definitions taken from OpenBSD's `bcrypt.c`, covered by that file's notice. |
| Citadel's bcrypt adaptation | The whole `CBcrypt` directory, including `include/bcrypt-kdf.h` | MIT License, Copyright (c) 2022 Orlandos. The directory was copied from `Sources/CCitadelBcrypt` of Citadel (https://github.com/orlandos-nl/Citadel); `bcrypt.h`, `blf.c`, `blf.h` and `include/bcrypt-kdf.h` are unchanged, and `bcrypt.c` and `bcrypt-kdf.c` were reformatted. The licence text is below. |

Citadel's licence:

```text
MIT License

Copyright (c) 2022 Orlandos

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

`Packages/NodexCore/` and `QA/LogicChecks/` are first-party internal packages. Apple system
frameworks used by the app are governed by the applicable Apple SDK agreement.

## Upstream NOTICE files

Apache-2.0 section 4(d) requires the contents of a component's `NOTICE` file to accompany
a distribution. Three shipped components have one. Their contents at the pinned releases
are reproduced below without change. Swift Atomics, Swift Collections, Swift System,
BoringSSL and SwiftNIO SSH have no `NOTICE` file.

### SwiftNIO 2.103.0 (`NOTICE.txt`)

```text

                            The SwiftNIO Project
                            ====================

Please visit the SwiftNIO web site for more information:

  * https://github.com/apple/swift-nio

Copyright 2017, 2018 The SwiftNIO Project

The SwiftNIO Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product is heavily influenced by Netty.

  * LICENSE (Apache License 2.0):
    * https://github.com/netty/netty/blob/4.1/LICENSE.txt
  * HOMEPAGE:
    * https://netty.io

---

This product contains NodeJS's llhttp.

  * LICENSE (MIT):
    * https://github.com/nodejs/llhttp/blob/1e1c5b43326494e97cf8244ff57475eb72a1b62c/LICENSE-MIT
  * HOMEPAGE:
    * https://github.com/nodejs/llhttp

---

This product contains "cpp_magic.h" from Thomas Nixon & Jonathan Heathcote's uSHET

  * LICENSE (MIT):
    * https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/lib/cpp_magic.h
  * HOMEPAGE:
    * https://github.com/18sg/uSHET

---

This product contains "sha1.c" and "sha1.h" from FreeBSD (Copyright (C) 1995, 1996, 1997, and 1998 WIDE Project)

  * LICENSE (BSD-3):
    * https://opensource.org/licenses/BSD-3-Clause
  * HOMEPAGE:
    * https://github.com/freebsd/freebsd-src

---

This product contains a derivation of Fabian Fett's 'Base64.swift'.

  * LICENSE (Apache License 2.0):
    * https://github.com/swift-extras/swift-extras-base64/blob/b8af49699d59ad065b801715a5009619100245ca/LICENSE
  * HOMEPAGE:
    * https://github.com/fabianfett/swift-base64-kit

---

This product contains a derivation of "XCTest+AsyncAwait.swift" & "StructuredConcurrencyHelpers" from AsyncHTTPClient.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swift-server/async-http-client

---

This product contains a derivation of "_TinyArray.swift" from SwiftCertificates.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-certificates

---

This product contains a derivation of the mocking infrastructure from Swift System.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-system

---

This product contains a derivation of "TokenBucket.swift" from Swift Package Manager.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swiftlang/swift-package-manager
```

### Swift Crypto 3.15.1 (`NOTICE.txt`)

```text
                            The SwiftCrypto Project
                            =======================

Please visit the SwiftCrypto web site for more information:

  * https://github.com/apple/swift-crypto

Copyright 2019 The SwiftCrypto Project

The SwiftCrypto Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product contains test vectors from Google's wycheproof project.

  * LICENSE (Apache License 2.0):
    * https://github.com/C2SP/wycheproof/blob/31387e2cd596587c859c611027b6a44d2e2b65ff/LICENSE
  * HOMEPAGE:
    * https://github.com/google/wycheproof

---

This product contains a derivation of various files from SwiftNIO.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-nio
```

### Swift ASN.1 1.7.3 (`NOTICE.txt`)

```text

                            The SwiftASN1 Project
                            =====================

Please visit the SwiftASN1 web site for more information:

  * https://github.com/apple/swift-asn1

Copyright 2022 The SwiftASN1 Project

The SwiftASN1 Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

---

This product contains derivations of various scripts from SwiftNIO.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-nio
    
---

This product contains derivations of various scripts from Swift OpenAPI Generator.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-openapi-generator
```
