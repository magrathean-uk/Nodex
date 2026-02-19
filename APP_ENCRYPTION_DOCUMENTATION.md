# App Encryption Documentation (Nodex)

## App Details
- App name: Nodex
- Bundle identifier: `com.magrathean.nodexApp`
- Version/build: `1.0 (1)`

## Export Compliance Summary
Nodex implements standard, publicly documented cryptographic algorithms for SSH connectivity, authentication, key parsing, and credential protection.

Nodex does **not** implement proprietary or unpublished encryption algorithms.

For App Store Connect, the applicable selection is:
- **Standard encryption algorithms instead of, or in addition to, using or accessing the encryption within Apple's operating system**

## Encryption Used by the App
1. SSH transport and authentication
- Implemented with SwiftNIO/NIOSSH and Apple crypto APIs.
- Key/signature algorithms: `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`, `ssh-rsa`, `rsa-sha2-256`, `rsa-sha2-512`.
- Hash/signature primitives include SHA-2 and (for legacy SSH RSA compatibility) SHA-1.

2. OpenSSH private key decryption during key import
- Symmetric ciphers: `aes128-ctr`, `aes256-ctr`.
- KDF: `bcrypt` PBKDF (OpenSSH format), with SHA-512 in the derivation flow.

3. Credential protection at rest
- Credentials and private key data are stored in Apple Keychain using Security framework APIs.
- Keychain accessibility class: `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.

4. Host key trust verification
- Host key fingerprints are computed using SHA-256.

## Crypto Libraries and Frameworks
- Apple frameworks: `Security`, `CommonCrypto`, `CryptoKit`
- Swift package: `apple/swift-crypto` (`Crypto` module)
- Swift package: `swift-nio` (`NIOSSH`)

## Proprietary Encryption Statement
Nodex contains no proprietary encryption algorithms and no custom/non-standard cryptographic scheme intended to replace established standards.

## Xcode Info.plist Configuration
Apple requires declaring encryption usage with `ITSAppUsesNonExemptEncryption`.

This project uses generated Info.plist files (`GENERATE_INFOPLIST_FILE = YES`), so configure the target build setting:
- `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO`

If you later switch to a physical `Info.plist`, add:

```xml
<key>ITSAppUsesNonExemptEncryption</key>
<false/>
```

## App Store Connect Copy/Paste Text
Nodex uses standard, publicly available encryption algorithms to provide SSH connectivity, host authentication, secure key import, and credential protection. The app supports Ed25519, ECDSA (P-256/P-384/P-521), and RSA SSH signatures (`ssh-rsa`, `rsa-sha2-256`, `rsa-sha2-512`). It uses AES-CTR (`aes128-ctr`/`aes256-ctr`) and bcrypt PBKDF for encrypted OpenSSH private key handling, and SHA-256/SHA-512 hashes in SSH workflows. User credentials and key material are stored using iOS Keychain APIs. Nodex does not use proprietary or non-standard encryption algorithms.

## Code References
- `Nodex/Services/SSH/Encryption/OpenSSHKeyParser.swift`
- `Nodex/Services/SSH/Encryption/BcryptKDF.swift`
- `Nodex/Services/SSH/Encryption/RSAKeySupport.swift`
- `Nodex/Services/SSH/Agent/AgentServerHandler.swift`
- `Nodex/Models/Stores/HostKeyTrustStore.swift`
- `Nodex/Models/Models.swift`
- `Nodex.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
- `Nodex.xcodeproj/project.pbxproj`
