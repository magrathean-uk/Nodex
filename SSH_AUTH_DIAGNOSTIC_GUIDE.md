# SSH Authentication Troubleshooting Guide - Nodex

## COMMON ISSUES & DIAGNOSTIC CHECKLIST

### Issue 1: "Encrypted private keys are not supported"
**Root Cause:** Key has passphrase but code always passes `nil` to parser
**Location:** `RealSSHExecutor.swift:752`
```swift
keys = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: nil)
```
**Workaround:**
- Import unencrypted key (use `ssh-keygen -p -f key -N "" -P "oldpass"`)

**To Fix Properly:**
- Need to add passphrase input flow in UI
- Pass passphrase to `delegateForKeyData(_:username:tracker:)`
- Would require prompt before connection

---

### Issue 2: "SSH key must be UTF-8 text data"
**Root Cause:** Binary key file or non-UTF8 encoding
**Diagnostic:**
```swift
guard let pem = String(data: data, encoding: .utf8) else {
    throw SSHError.connectionFailed("SSH key must be UTF-8 text data.")
}
```
**Check:**
- File must be PEM or OpenSSH text format
- Not binary format
- Correct encoding

**Workaround:**
- Convert key: `ssh-keygen -p -N "" -m pem -f key`

---

### Issue 3: "Unsupported private key format"
**Root Cause:** Key type not in supported list
**Location:** `OpenSSHKeyParser.swift:289-303`
**Supported:**
- `ssh-ed25519`
- `ecdsa-sha2-nistp256/384/521`
- `ssh-rsa` (with RSA support registered)
- PEM: P256, P384, P521 ECDSA only

**Unsupported:**
- DSA, ECDSA with other curves
- Encrypted OpenSSH format without passphrase UI
- Putty PPK format

---

### Issue 4: "No valid SSH key found in the imported file"
**Root Cause:** Parser returned empty key list
**Possible Causes:**
1. Multiple keys in file - only single key supported (Line 313-315)
2. Invalid key material after decryption
3. Checksum mismatch in OpenSSH format (Line 353-358)

**Check:**
```swift
guard header.publicKeys.count == 1 else {
    throw OpenSSHKeyParserError.invalidFormat
}
```

---

### Issue 5: "SSH Key not found in Keychain"
**Root Cause:** Key data wasn't saved to keychain or was deleted
**Location:** `RealSSHExecutor.swift:736-738`
```swift
guard let keyData = KeychainHelper.read(id: id) else {
    throw SSHError.connectionFailed("SSH Key not found in Keychain")
}
```

**Debug:**
- Check if KeychainID was correctly generated (Models.swift:144-150)
- In simulator, check UserDefaults for key `"nodex.keychain.simulator.{id}"`
- On device, verify keychain isn't corrupted

**Location to Check:**
```swift
enum KeychainID {
    static func auth(for serverID: UUID) -> String {
        "auth-\(serverID.uuidString)"  // ⬅️ Used for SSH keys
    }
}
```

---

### Issue 6: "Wrong username or private key"
**Root Cause:** Key authentication failed on SSH server
**Diagnostic Flow:**
1. Key was successfully parsed ✓
2. Multi-offer delegate tried all key variants
3. Server rejected all variants
4. AuthAttemptTracker.markFailure(.badCredentials)
5. Message shown to user

**Check:**
- Public key on server matches private key
- Username is correct
- Server allows public key auth (not disabled)
- Key permissions correct on remote (`~/.ssh/authorized_keys`)

**Location:** `RealSSHExecutor.swift:1003-1011`
```swift
guard !remainingOffers.isEmpty else {
    tracker?.markFailure(.badCredentials)
    nextChallengePromise.succeed(nil)
    return
}
```

---

### Issue 7: "Key authentication is not allowed by this server"
**Root Cause:** Server doesn't support public key auth
**Location:** `RealSSHExecutor.swift:998-1001`
```swift
guard availableMethods.contains(.publicKey) else {
    tracker?.markFailure(.unsupportedMethod)
    nextChallengePromise.succeed(nil)
    return
}
```

**Check Server:**
```bash
# On remote, check sshd_config
grep PubkeyAuthentication /etc/ssh/sshd_config
# Should be 'yes' or uncommented
```

---

### Issue 8: "Unsupported OpenSSH key cipher"
**Root Cause:** Encryption cipher not supported
**Location:** `OpenSSHKeyParser.swift:123-132`
```swift
private struct CipherInfo {
    let name: String
    let keyLength: Int
    let ivLength: Int
    
    static func info(for name: String) -> CipherInfo? {
        switch name {
        case "aes128-ctr":
            return CipherInfo(name: name, keyLength: 16, ivLength: 16)
        case "aes256-ctr":
            return CipherInfo(name: name, keyLength: 32, ivLength: 16)
        default:
            return nil  // ⚠️ Unsupported cipher
        }
    }
}
```

**Supported Ciphers:**
- `none` (unencrypted)
- `aes128-ctr`
- `aes256-ctr`

**Unsupported:**
- `aes128-cbc`, `aes256-cbc`
- `des-cbc`, `3des-cbc`
- Any other cipher

**Workaround:**
```bash
# Re-encrypt with supported cipher
ssh-keygen -p -f key -Z aes256-ctr
```

---

### Issue 9: "Invalid OpenSSH private key format"
**Root Cause:** Header parsing failed
**Check Points:**
1. File must start with: `-----BEGIN OPENSSH PRIVATE KEY-----`
2. File must end with: `-----END OPENSSH PRIVATE KEY-----`
3. Base64 payload must be valid

**Location:** `OpenSSHKeyParser.swift:142-144`
```swift
let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
guard trimmed.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
    throw OpenSSHKeyParserError.invalidFormat
}
```

**Generate Valid Key:**
```bash
ssh-keygen -t ed25519 -f id_ed25519
# or
ssh-keygen -t rsa -b 4096 -f id_rsa -m RFC4716  # Will be wrong format
ssh-keygen -p -f id_rsa -m pem -N ""  # Convert to OpenSSH
```

---

### Issue 10: "OpenSSH key data is invalid"
**Root Cause:** Parsed data doesn't match expected structure
**Possible:**
1. Checksum mismatch after decryption (Line 353-358)
2. Invalid key material size
3. Truncated file

**Ed25519 Check (Line 402):**
```swift
guard privateKeyData.count >= 32 else {
    throw OpenSSHKeyParserError.invalidKeyData
}
```

**ECDSA Big Int Check (Line 444):**
```swift
let raw = normalizeBigInt(privateKeyMPInt, to: curve.keySize)
// P256: 32 bytes, P384: 48 bytes, P521: 66 bytes
```

---

## DEBUG CHECKLIST

### For Key Import Issues:
- [ ] File is text (PEM or OpenSSH format), not binary
- [ ] Encoding is UTF-8
- [ ] File is not truncated
- [ ] Format markers are correct: `-----BEGIN OPENSSH PRIVATE KEY-----`
- [ ] If encrypted, try unencrypted version
- [ ] Key type is: Ed25519, ECDSA (P256/P384/P521), or RSA

### For Connection Issues:
- [ ] Keychain ID correctly generated from server UUID
- [ ] On simulator: Check UserDefaults key `"nodex.keychain.simulator.auth-{uuid}"`
- [ ] On device: Keychain not locked/corrupted
- [ ] Server has public key in `~/.ssh/authorized_keys`
- [ ] Username matches `~authorized_keys` key comment
- [ ] Server allows public key auth (check sshd_config)
- [ ] SSH port is correct (default 22)

### For Parsing Issues:
- [ ] Passphrase UI not yet implemented (passphrase always nil)
- [ ] RSA algorithms registered in SSHClient.init
- [ ] Multiple keys in file - only single key supported

---

## KEY CODE ENTRY POINTS FOR FIXING

### To Add Passphrase Support:
1. **delegateForKeyData** (Line 745): Add passphrase parameter
   ```swift
   private static func delegateForKeyData(
       _ data: Data,
       username: String,
       tracker: AuthAttemptTracker?,
       passphrase: String?  // ← ADD THIS
   ) throws -> NIOSSHClientUserAuthenticationDelegate {
       let keys = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: passphrase)
   ```

2. **createAuthDelegate** (Line 713): Pass passphrase from somewhere
   ```swift
   return try delegateForKeyData(data, username: host.username, tracker: tracker, passphrase: ???)
   ```

3. Need to add passphrase prompt/storage mechanism

### To Support Multiple Keys:
1. **parsePrivateKeyBuffer** (Line 313): Remove single-key check
   ```swift
   guard header.publicKeys.count == 1 else {  // ← REMOVE THIS
       throw OpenSSHKeyParserError.invalidFormat
   }
   ```

2. **delegateForKeyData**: Create multi-key file logic

### To Support More Ciphers:
1. **CipherInfo.info** (Line 123): Add cases
   ```swift
   case "aes128-cbc":
       return CipherInfo(name: name, keyLength: 16, ivLength: 16)
   case "aes256-cbc":
       return CipherInfo(name: name, keyLength: 32, ivLength: 16)
   ```

2. But CCCryptorCreateWithMode would need CBC mode added

---

## TESTING COMMANDS

```bash
# Generate test keys
ssh-keygen -t ed25519 -f ed25519_key -N ""
ssh-keygen -t rsa -b 2048 -f rsa_key -N "" -m RFC4716
ssh-keygen -p -f rsa_key -m pem -N ""
ssh-keygen -t ecdsa -b 256 -f ecdsa_key -N ""

# Check key format
head -1 ed25519_key
# Output: -----BEGIN OPENSSH PRIVATE KEY-----

# Check if encrypted
grep -q "ENCRYPTED" ed25519_key && echo "Encrypted" || echo "Not encrypted"

# Create encrypted version
ssh-keygen -p -f ed25519_key -N "password"

# Check cipher used
openssl ec -in ecdsa_key -text -noout
```

