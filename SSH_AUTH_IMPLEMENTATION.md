# SSH Authentication Implementation Analysis - Nodex

## Overview
Nodex implements SSH key-based authentication with support for multiple key formats. The system uses:
- **NIOSSH** (Swift-NIO SSH package) for the underlying SSH protocol
- **OpenSSHPrivateKeyParser** for parsing OpenSSH format keys
- **Keychain** (Security framework) for secure private key storage
- **HostConfig** model to store authentication method configuration

---

## 1. AUTHENTICATION FLOW DIAGRAM

```
User Imports Key
    ↓
KeychainHelper.save(keyData) → Stores in Keychain/UserDefaults
    ↓
HostConfig.authMethod = .keyData(keychainID)
    ↓
SSH Connection Initiated
    ↓
RealSSHExecutor.createAuthDelegate()
    ↓
KeychainHelper.read(id) → Retrieves raw key data
    ↓
OpenSSHPrivateKeyParser.parseKeyVariants() → Parses key
    ↓
SSHMultiOfferAuthDelegate → Tries each key variant
    ↓
SSH Server Authentication Success/Failure
    ↓
AuthAttemptTracker logs failure reason
```

---

## 2. KEY FILES INVOLVED

| File | Purpose |
|------|---------|
| `OpenSSHKeyParser.swift` | Parses OpenSSH format private keys |
| `RealSSHExecutor.swift` | Main SSH client executor with auth setup |
| `Models.swift` | `HostConfig`, `AuthMethod`, `KeychainHelper` |
| `SSHAbstractions.swift` | `SSHError` enum |
| `SSHModels.swift` | `SSHAuthentication`, `SSHKeyMaterial` |
| `RSAKeySupport.swift` | RSA key handling and signing |

---

## 3. KEY TYPES SUPPORTED

### OpenSSHPrivateKeyParser Supported Formats:

**From OpenSSH format (-----BEGIN OPENSSH PRIVATE KEY-----)**
- `ssh-ed25519` → **Ed25519** (Curve25519.Signing.PrivateKey)
- `ecdsa-sha2-nistp256` → **ECDSA P-256** (P256.Signing.PrivateKey)
- `ecdsa-sha2-nistp384` → **ECDSA P-384** (P384.Signing.PrivateKey)
- `ecdsa-sha2-nistp521` → **ECDSA P-521** (P521.Signing.PrivateKey)
- `ssh-rsa` → **RSA** (RSAKeyMaterial)

**Fallback PEM format support:**
- P256, P384, P521 ECDSA (via `PrivateKey(pemRepresentation:)`)

**Encryption Support:**
- ✅ Unencrypted keys only
- ✅ Encrypted with AES-128-CTR or AES-256-CTR + bcrypt KDF
- ❌ **NOTE:** Encrypted keys require passphrase, but current implementation throws error if encrypted

---

## 4. OPENSSHKEYPARSING IMPLEMENTATION

### Entry Points:

```swift
// Parse from Data
public static func parse(_ data: Data, passphrase: String?) throws -> NIOSSHPrivateKey

// Parse from String
public static func parse(_ text: String, passphrase: String?) throws -> NIOSSHPrivateKey

// Parse all key variants (for multi-offer)
public static func parseKeyVariants(_ data: Data, passphrase: String?) throws -> [NIOSSHPrivateKey]

// Check if encrypted
public static func isEncrypted(_ data: Data) throws -> Bool

// Get public key info
public static func publicKeyInfo(_ data: Data) throws -> OpenSSHPublicKeyInfo
```

### Key Parsing Flow:

```swift
// Lines 42-52 in OpenSSHKeyParser.swift
public static func parse(_ data: Data, passphrase: String?) throws -> NIOSSHPrivateKey {
    guard let text = String(data: data, encoding: .utf8) else {
        throw OpenSSHKeyParserError.invalidFormat
    }
    return try parse(text, passphrase: passphrase)
}

public static func parse(_ text: String, passphrase: String?) throws -> NIOSSHPrivateKey {
    let parsed = try parseKeyMaterial(from: text, passphrase: passphrase)
    return preferredPrivateKey(from: parsed)
}
```

### Detailed Parsing Steps:

**Step 1: Parse Header (Lines 140-200)**
```swift
private static func parseHeader(from text: String) throws -> OpenSSHKeyHeader {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
        throw OpenSSHKeyParserError.invalidFormat
    }
    // Extract base64 payload between markers
    let base64Payload = trimmed
        .replacingOccurrences(of: "-----BEGIN OPENSSH PRIVATE KEY-----", with: "")
        .replacingOccurrences(of: "-----END OPENSSH PRIVATE KEY-----", with: "")
        .replacingOccurrences(of: "\n", with: "")
    
    // Decode and parse header structure
}
```

**Step 2: Decrypt if Needed (Lines 305-350)**
```swift
private static func parsePrivateKeyBuffer(from text: String, passphrase: String?) throws -> ByteBuffer {
    let header = try parseHeader(from: text)
    
    if header.cipherName != "none", passphrase == nil {
        throw OpenSSHKeyParserError.encryptedKeyUnsupported  // ⚠️ KEY LIMITATION
    }
    
    let privateKeyData: Data
    switch header.cipherName {
    case "none":
        privateKeyData = header.privateKeyData
    default:
        guard let cipher = CipherInfo.info(for: header.cipherName),
            header.kdfName == "bcrypt"
        else {
            throw OpenSSHKeyParserError.unsupportedCipher
        }
        // Derive key material using bcrypt KDF
        let keyMaterial = try BcryptKDF.deriveKey(
            password: passwordData,
            salt: options.salt,
            rounds: options.rounds,
            length: cipher.keyLength + cipher.ivLength
        )
        // Decrypt using AES-CTR
        privateKeyData = try aesCTRDecrypt(
            header.privateKeyData,
            key: key,
            iv: iv
        )
    }
    return ByteBuffer(data: privateKeyData)
}
```

**Step 3: Parse Key Type (Lines 281-303)**
```swift
private static func parseKeyMaterial(from text: String, passphrase: String?) throws -> ParsedKeyMaterial {
    var privateKeyBuffer = try parsePrivateKeyBuffer(from: text, passphrase: passphrase)
    guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
        throw OpenSSHKeyParserError.invalidKeyType
    }
    
    switch keyType {
    case "ssh-ed25519":
        return .ed25519(try parseEd25519Key(from: &privateKeyBuffer))
    case "ecdsa-sha2-nistp256":
        return try parseECDSAKey(from: &privateKeyBuffer, curve: .p256)
    case "ecdsa-sha2-nistp384":
        return try parseECDSAKey(from: &privateKeyBuffer, curve: .p384)
    case "ecdsa-sha2-nistp521":
        return try parseECDSAKey(from: &privateKeyBuffer, curve: .p521)
    case "ssh-rsa":
        return .rsa(try parseRSAKey(from: &privateKeyBuffer))
    default:
        throw OpenSSHKeyParserError.invalidKeyType
    }
}
```

**Step 4: Parse Specific Key Type**

**Ed25519 (Lines 393-408):**
```swift
private static func parseEd25519Key(from buffer: inout ByteBuffer) throws
    -> Curve25519.Signing.PrivateKey
{
    guard buffer.readSSHString() != nil,  // public key
        let privateKeyData = buffer.readSSHString()
    else {
        throw OpenSSHKeyParserError.invalidKeyData
    }
    
    guard privateKeyData.count >= 32 else {
        throw OpenSSHKeyParserError.invalidKeyData
    }
    
    let seed = Data(privateKeyData.prefix(32))  // Take first 32 bytes as seed
    return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
}
```

**ECDSA (Lines 432-453):**
```swift
private static func parseECDSAKey(from buffer: inout ByteBuffer, curve: ECDSACurve) throws
    -> ParsedKeyMaterial
{
    guard let curveName = buffer.readSSHStringAsString(), curveName == curve.curveName else {
        throw OpenSSHKeyParserError.invalidKeyData
    }
    guard buffer.readSSHString() != nil,  // public key
        let privateKeyMPInt = buffer.readSSHString()
    else {
        throw OpenSSHKeyParserError.invalidKeyData
    }
    
    let raw = normalizeBigInt(privateKeyMPInt, to: curve.keySize)
    
    switch curve {
    case .p256:
        return .ecdsaP256(try P256.Signing.PrivateKey(rawRepresentation: raw))
    case .p384:
        return .ecdsaP384(try P384.Signing.PrivateKey(rawRepresentation: raw))
    case .p521:
        return .ecdsaP521(try P521.Signing.PrivateKey(rawRepresentation: raw))
    }
}
```

**RSA (Lines 456-475):**
```swift
private static func parseRSAKey(from buffer: inout ByteBuffer) throws -> RSAKeyMaterial {
    guard let modulus = buffer.readSSHString(),
        let publicExponent = buffer.readSSHString(),
        let privateExponent = buffer.readSSHString(),
        let coefficient = buffer.readSSHString(),
        let prime1 = buffer.readSSHString(),
        let prime2 = buffer.readSSHString()
    else {
        throw OpenSSHKeyParserError.invalidKeyData
    }
    
    return RSAKeyMaterial(
        modulus: modulus,
        publicExponent: publicExponent,
        privateExponent: privateExponent,
        prime1: prime1,
        prime2: prime2,
        coefficient: coefficient
    )
}
```

---

## 5. HOSTCONFIG MODEL - AUTHENTICATION FIELDS

### HostConfig Definition (Models.swift, Lines 286-299):

```swift
struct HostConfig: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var displayName: String
    var hostname: String
    var port: Int
    var username: String
    var authMethod: AuthMethod = .none  // ⬅️ KEY FIELD
    var sudoKeychainID: String?         // Optional sudo password stored in keychain
    var pollIntervalSeconds: Int
    var alertLookbackMinutes: Int
    var publicIPEnabled: Bool = true
    var distro: DistroFamily = .debian
    var capabilities: ServerCapabilities?
}
```

### AuthMethod Enum (Models.swift, Lines 153-190):

```swift
enum AuthMethod: Codable, Equatable, Sendable {
    case password(keychainID: String)       // Password auth with keychain storage
    case keyFile(String)                    // Path to SSH key file on device
    case keyData(keychainID: String)        // Raw key data stored in keychain
    case none                               // No authentication
    
    private enum CodingKeys: String, CodingKey {
        case password, keyFile, keyData, none
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .password(let id):
            try container.encode(id, forKey: .password)
        case .keyFile(let path):
            try container.encode(path, forKey: .keyFile)
        case .keyData(let id):
            try container.encode(id, forKey: .keyData)
        case .none:
            try container.encode(true, forKey: .none)
        }
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(String.self, forKey: .password) {
            self = .password(keychainID: id)
        } else if let path = try container.decodeIfPresent(String.self, forKey: .keyFile) {
            self = .keyFile(path)
        } else if let id = try container.decodeIfPresent(String.self, forKey: .keyData) {
            self = .keyData(keychainID: id)
        } else {
            self = .none
        }
    }
}
```

---

## 6. KEYCHAIN HELPER - KEY STORAGE & RETRIEVAL

### KeychainHelper Enum (Models.swift, Lines 6-130):

**Save Key Data:**
```swift
static func save(id: String, data: Data) throws {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,  // Bundle identifier
        kSecAttrAccount as String: id,       // Unique ID for this key/password
        kSecValueData as String: data,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]
    
    let status = SecItemAdd(query as CFDictionary, nil)
    if status == errSecDuplicateItem {
        // Update existing entry
        let updateQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        let updateStatus = SecItemUpdate(updateQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus != errSecSuccess {
            #if targetEnvironment(simulator)
                saveSimulatorFallback(id: id, data: data)
                return
            #else
                throw KeychainError.updateFailed(updateStatus)
            #endif
        }
    } else if status != errSecSuccess {
        #if targetEnvironment(simulator)
            saveSimulatorFallback(id: id, data: data)
            return
        #else
            throw KeychainError.saveFailed(status)
        #endif
    }
}
```

**Retrieve Key Data:**
```swift
static func read(id: String) -> Data? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: id,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]
    
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    
    if status == errSecSuccess {
        return result as? Data
    }
    #if targetEnvironment(simulator)
        return readSimulatorFallback(id: id)  // Falls back to UserDefaults
    #else
        return nil
    #endif
}
```

**Delete:**
```swift
static func delete(id: String) {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: id,
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]
    SecItemDelete(query as CFDictionary)
    #if targetEnvironment(simulator)
        deleteSimulatorFallback(id: id)
    #endif
}
```

### KeychainID Generator:
```swift
enum KeychainID {
    static func auth(for serverID: UUID) -> String {
        "auth-\(serverID.uuidString)"
    }
    
    static func sudo(for serverID: UUID) -> String {
        "sudo-\(serverID.uuidString)"
    }
}
```

### Device Storage Notes:
- **Real Device:** Uses Security framework with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
  - Data persists after device is unlocked first time
  - Not synced to iCloud
- **Simulator:** Falls back to UserDefaults with prefix `"nodex.keychain.simulator."`

---

## 7. SSHCLIENT & REALSSHEXECUTOR - AUTH SETUP

### Connection Initialization (RealSSHExecutor.swift, Lines 422-450):

```swift
private func performConnect(
    to server: HostConfig,
    group: MultiThreadedEventLoopGroup,
    authTracker: AuthAttemptTracker?
) async throws -> Channel {
    return try await withCheckedThrowingContinuation { continuation in
        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(30))
            .channelInitializer { channel in
                // CREATE AUTH DELEGATE
                let authDelegate: NIOSSHClientUserAuthenticationDelegate
                do {
                    authDelegate = try Self.createAuthDelegate(
                        for: server, tracker: authTracker)
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
                
                // HOST KEY VERIFICATION
                let serverAuth = HostKeyVerificationDelegate(server: server)
                
                // CREATE SSH HANDLER WITH DELEGATES
                let handler = NIOSSHHandler(
                    role: .client(
                        .init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil
                )
                
                do {
                    try channel.pipeline.syncOperations.addHandler(handler)
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }
        // ... connection logic
    }
}
```

### createAuthDelegate - MAIN AUTH SETUP (Lines 713-771):

```swift
private static func createAuthDelegate(
    for host: HostConfig,
    tracker: AuthAttemptTracker?
) throws -> NIOSSHClientUserAuthenticationDelegate {
    switch host.authMethod {
    
    // ==================== PASSWORD AUTH ====================
    case .password(let id):
        guard let pwdData = KeychainHelper.read(id: id),
            let pwd = String(data: pwdData, encoding: .utf8)
        else {
            throw SSHError.connectionFailed("Password not found in Keychain")
        }
        return SSHAuthDelegate(
            offer: NIOSSHUserAuthenticationOffer(
                username: host.username,
                serviceName: "ssh-connection",
                offer: .password(.init(password: pwd))
            ),
            tracker: tracker
        )
    
    // ==================== KEY FILE AUTH ====================
    case .keyFile(let path):
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try delegateForKeyData(data, username: host.username, tracker: tracker)
    
    // ==================== KEYCHAIN KEY AUTH ====================
    case .keyData(let id):
        guard let keyData = KeychainHelper.read(id: id) else {
            throw SSHError.connectionFailed("SSH Key not found in Keychain")
        }
        return try delegateForKeyData(keyData, username: host.username, tracker: tracker)
    
    // ==================== NO AUTH ====================
    case .none:
        throw SSHError.connectionFailed("No authentication configured")
    }
}
```

### delegateForKeyData - KEY PARSING & DELEGATION (Lines 745-771):

```swift
private static func delegateForKeyData(
    _ data: Data,
    username: String,
    tracker: AuthAttemptTracker?
) throws -> NIOSSHClientUserAuthenticationDelegate {
    let keys: [NIOSSHPrivateKey]
    do {
        // ⚠️ NOTE: passphrase is ALWAYS nil - encrypted keys not supported yet
        keys = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: nil)
    } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
        throw SSHError.connectionFailed(
            "Encrypted private keys are not supported. Import an unencrypted key.")
    } catch {
        throw SSHError.connectionFailed(
            "Could not parse SSH key: \(error.localizedDescription)")
    }
    
    guard !keys.isEmpty else {
        throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
    }
    
    // CREATE OFFER FOR EACH KEY VARIANT
    let offers = keys.map { key in
        NIOSSHUserAuthenticationOffer(
            username: username,
            serviceName: "ssh-connection",
            offer: .privateKey(.init(privateKey: key))
        )
    }
    
    // USE MULTI-OFFER DELEGATE TO TRY EACH KEY
    return SSHMultiOfferAuthDelegate(offers: offers, tracker: tracker)
}
```

---

## 8. SSH AUTHENTICATION DELEGATES

### SSHAuthDelegate - Single Auth Method (Lines 938-980):

```swift
private final class SSHAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    let offer: NIOSSHUserAuthenticationOffer
    private let tracker: AuthAttemptTracker?
    private var didOffer = false
    
    init(offer: NIOSSHUserAuthenticationOffer, tracker: AuthAttemptTracker?) {
        self.offer = offer
        self.tracker = tracker
    }
    
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        if didOffer {
            tracker?.markFailure(.badCredentials)  // Already tried, failed
            nextChallengePromise.succeed(nil)
            return
        }
        
        if !supports(availableMethods) {
            tracker?.markFailure(.unsupportedMethod)  // Server doesn't support this method
            nextChallengePromise.succeed(nil)
            return
        }
        
        didOffer = true
        nextChallengePromise.succeed(offer)  // Send auth offer
    }
    
    private func supports(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> Bool {
        switch offer.offer {
        case .password:
            return methods.contains(.password)
        case .privateKey:
            return methods.contains(.publicKey)
        case .hostBased:
            return methods.contains(.hostBased)
        case .none:
            return true
        }
    }
}
```

### SSHMultiOfferAuthDelegate - Multiple Keys (Lines 982-1012):

```swift
private final class SSHMultiOfferAuthDelegate: NIOSSHClientUserAuthenticationDelegate,
    @unchecked Sendable
{
    private var remainingOffers: [NIOSSHUserAuthenticationOffer]
    private var hasOffered = false
    private let tracker: AuthAttemptTracker?
    
    init(offers: [NIOSSHUserAuthenticationOffer], tracker: AuthAttemptTracker?) {
        self.remainingOffers = offers
        self.tracker = tracker
    }
    
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey) else {
            tracker?.markFailure(.unsupportedMethod)
            nextChallengePromise.succeed(nil)  // Server doesn't support public key auth
            return
        }
        
        guard !remainingOffers.isEmpty else {
            tracker?.markFailure(.badCredentials)  // Tried all keys, none worked
            nextChallengePromise.succeed(nil)
            return
        }
        
        hasOffered = true
        let offer = remainingOffers.removeFirst()  // Try next key variant
        nextChallengePromise.succeed(offer)
    }
}
```

---

## 9. ERROR HANDLING IN AUTHENTICATION

### SSHError Enum (SSHAbstractions.swift, Lines 3-33):

```swift
enum SSHError: Error, LocalizedError, Sendable {
    case notImplemented
    case connectionFailed(String)
    case commandFailed(String)
    case authenticationFailed(String)  // ⬅️ Auth-specific errors
    case parseError(String)
    case timeout
    case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
    case hostKeyNotTrusted(host: String)
    
    var errorDescription: String? {
        switch self {
        case .connectionFailed(let message):
            return "SSH connection failed: \(message)"
        case .authenticationFailed(let message):
            return "Authentication failed: \(message)"
        // ...
        }
    }
}
```

### Auth Failure Detection (Lines 652-709):

```swift
private func authFailureError(for server: HostConfig) -> SSHError? {
    // Get the tracker for this server's ID
    let id = ServerID(server)
    guard let tracker = authTrackers[id] else { return nil }
    
    // Determine failure reason
    if let reason = tracker.failureReason {
        let message = Self.authFailureMessage(for: tracker, reason: reason)
        return .authenticationFailed(message)
    }
    return nil
}

private static func authFailureMessage(for tracker: AuthAttemptTracker, reason: AuthFailureReason) -> String {
    switch (tracker.offerKind, reason) {
    case (.password, .unsupportedMethod):
        return "Password authentication is not allowed by this server."
    case (.key, .unsupportedMethod):
        return "Key authentication is not allowed by this server."
    case (.password, .badCredentials):
        return "Wrong username or password."
    case (.key, .badCredentials):
        return "Wrong username or private key."  // ⬅️ Key auth failure
    case (.none, _):
        return "Authentication failed."
    }
}
```

### AuthAttemptTracker (Lines 827-846):

```swift
private final class AuthAttemptTracker: @unchecked Sendable {
    let offerKind: AuthOfferKind  // .password, .key, or .none
    private let failureBox = NIOLockedValueBox<AuthFailureReason?>(nil)
    
    init(offerKind: AuthOfferKind) {
        self.offerKind = offerKind
    }
    
    var failureReason: AuthFailureReason? {
        failureBox.withLockedValue { $0 }
    }
    
    func markFailure(_ reason: AuthFailureReason) {
        failureBox.withLockedValue { value in
            if value == nil {
                value = reason  // Only set first failure
            }
        }
    }
}
```

### Key Import Error Handling (Lines 776-812):

```swift
func validatePrivateKeyData(_ data: Data) throws {
    _ = try parsePrivateKey(from: data)
}

private func parsePrivateKey(from data: Data) throws -> NIOSSHPrivateKey {
    do {
        return try OpenSSHPrivateKeyParser.parse(data, passphrase: nil)
    } catch OpenSSHKeyParserError.invalidFormat {
        // Fall back to traditional PEM parsing
    } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
        throw SSHError.connectionFailed(
            "Encrypted private keys are not supported. Import an unencrypted key.")
    } catch {
        throw SSHError.connectionFailed(error.localizedDescription)
    }
    
    guard let pem = String(data: data, encoding: .utf8) else {
        throw SSHError.connectionFailed("SSH key must be UTF-8 text data.")
    }
    return try parsePrivateKey(from: pem)
}

private func parsePrivateKey(from pem: String) throws -> NIOSSHPrivateKey {
    if let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p256Key: key)
    }
    if let key = try? P384.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p384Key: key)
    }
    if let key = try? P521.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p521Key: key)
    }
    throw SSHError.connectionFailed(
        "Unsupported private key format. Supported: OpenSSH Ed25519/RSA/ECDSA and unencrypted ECDSA PEM.")
}
```

---

## 10. KNOWN LIMITATIONS & ISSUES

### 🚨 **CRITICAL LIMITATIONS:**

1. **No Encrypted Key Support**
   - Line 309: `if header.cipherName != "none", passphrase == nil`
   - Throws `OpenSSHKeyParserError.encryptedKeyUnsupported`
   - **Impact:** Users MUST import unencrypted keys
   - **Location:** OpenSSHKeyParser.swift:753-755 and 785-787

2. **No Passphrase Support in Delegation**
   - Line 752: `keys = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: nil)`
   - Passphrase is ALWAYS nil when delegating to NIOSSH
   - **Location:** RealSSHExecutor.swift:752

3. **RSA Support Notes**
   - RSA algorithms must be explicitly registered (Line 10-12 in RealSSHExecutor)
   - `RSAKeySupport.registerAlgorithms()` called at actor init
   - Supports: `ssh-rsa`, `rsa-sha2-256`, `rsa-sha2-512`
   - **Limitation:** Only supports unencrypted RSA keys

4. **Key Variant Handling**
   - RSA keys return multiple variants: SHA512, SHA256, SHA1
   - All variants offered to server (Lines 63-69 in RSAKeySupport.swift)
   - **Location:** SSHMultiOfferAuthDelegate tries each sequentially

5. **Keychain Fallback**
   - In simulator, falls back to UserDefaults
   - On device, uses Security framework with specific accessibility level
   - **Caveat:** Simulator data not encrypted

---

## 11. DATA FLOW SUMMARY

### Complete Authentication Sequence:

```
┌─────────────────────────────────────────────────────┐
│ 1. User Initiates Connection                        │
│    SSHClient.execute(on: server, command: ...)      │
└────────────────┬────────────────────────────────────┘
                 │
┌────────────────▼────────────────────────────────────┐
│ 2. Resolve Connection                               │
│    resolveConnection(for: server)                   │
│    └─ Create/reuse ActiveConnection                 │
│    └─ Create AuthAttemptTracker                     │
└────────────────┬────────────────────────────────────┘
                 │
┌────────────────▼────────────────────────────────────┐
│ 3. Establish TCP Connection                         │
│    performConnect(to: server)                       │
│    └─ ClientBootstrap(...).connect()                │
└────────────────┬────────────────────────────────────┘
                 │
┌────────────────▼────────────────────────────────────┐
│ 4. Create Auth Delegate                             │
│    createAuthDelegate(for: server, tracker)         │
│                                                      │
│    For KeyAuth:                                     │
│    ├─ KeychainHelper.read(id) → keyData            │
│    ├─ OpenSSHPrivateKeyParser.parseKeyVariants()   │
│    │  ├─ parseHeader() → extract OpenSSH format    │
│    │  ├─ parsePrivateKeyBuffer() → decrypt if need │
│    │  ├─ parseKeyMaterial() → identify key type    │
│    │  └─ parseEd25519/ECDSA/RSAKey() → crypto key  │
│    └─ SSHMultiOfferAuthDelegate([offers])          │
└────────────────┬────────────────────────────────────┘
                 │
┌────────────────▼────────────────────────────────────┐
│ 5. SSH Protocol Negotiation                         │
│    NIOSSHHandler with user + server delegates      │
│    ├─ Key exchange                                  │
│    ├─ Server host key verification                 │
│    └─ User authentication starts                   │
└────────────────┬────────────────────────────────────┘
                 │
┌────────────────▼────────────────────────────────────┐
│ 6. SSH User Authentication                          │
│    SSHMultiOfferAuthDelegate.nextAuthenticationType │
│    ├─ Check server supports .publicKey             │
│    ├─ Offer first key variant                      │
│    ├─ If rejected, offer next variant              │
│    └─ If all fail, tracker.markFailure()           │
└────────────────┬────────────────────────────────────┘
                 │
┌────────────────▼────────────────────────────────────┐
│ 7. Result Handling                                  │
│    Success: Channel active, ready for commands     │
│    Failure: authFailureError() → SSHError raised   │
│    └─ Caught and message shown to user             │
└─────────────────────────────────────────────────────┘
```

---

## 12. SUMMARY TABLE

| Component | Details |
|-----------|---------|
| **Parser** | `OpenSSHPrivateKeyParser` - Handles OpenSSH binary format with encryption support |
| **Key Types** | Ed25519, ECDSA (P256/P384/P521), RSA |
| **Encryption** | AES-128/256-CTR with bcrypt KDF, but **not exposed to user** |
| **Storage** | Keychain (device) / UserDefaults (simulator) |
| **Auth Methods** | Password, Key (file/keychain), None |
| **Multi-Key** | Automatic variant offering (RSA SHA variants, ECDSA curves) |
| **Error Tracking** | `AuthAttemptTracker` with `AuthOfferKind` and `AuthFailureReason` |
| **Delegates** | `SSHAuthDelegate` (single), `SSHMultiOfferAuthDelegate` (multiple) |
| **Host Key Verification** | `HostKeyVerificationDelegate` with trust prompt system |

