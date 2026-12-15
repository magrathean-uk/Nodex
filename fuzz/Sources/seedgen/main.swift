// Not a fuzz target. Writes the ssh-agent seeds that need real signatures: session-bind@openssh.com requests whose
// host-key signature over the session id verifies, for every host key type the agent accepts. Keys are generated per
// run and thrown away. Usage: seedgen <output-dir>   (writes <output-dir>/ssh-agent/session-bind-*)
import Crypto
import _CryptoExtras
import Foundation

func u32(_ v: Int) -> Data { Data([UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]) }
func s(_ d: Data) -> Data { u32(d.count) + d }
func s(_ t: String) -> Data { s(Data(t.utf8)) }
func mpint(_ d: Data) -> Data {
    var bytes = Array(d)
    while bytes.first == 0 { bytes.removeFirst() }
    if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
    return s(Data(bytes))
}
func frame(_ payload: Data) -> Data { u32(payload.count) + payload }

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".").appendingPathComponent("ssh-agent")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let sessionID = Data((0..<32).map { UInt8($0 &* 3 &+ 1) })

func bind(hostKey: Data, signature: Data, forwarding: Bool, session: Data = sessionID) -> Data {
    var p = Data([0x1b])
    p += s("session-bind@openssh.com") + s(hostKey) + s(session) + s(signature) + Data([forwarding ? 1 : 0])
    return frame(p)
}

func write(_ name: String, _ stream: Data, selector: UInt8 = 0) throws {
    try (Data([selector]) + stream).write(to: out.appendingPathComponent(name))
}

// ed25519
do {
    let key = Curve25519.Signing.PrivateKey()
    let host = s("ssh-ed25519") + s(key.publicKey.rawRepresentation)
    let sig = s("ssh-ed25519") + s(try key.signature(for: sessionID))
    try write("session-bind-ed25519", bind(hostKey: host, signature: sig, forwarding: false))
    try write("session-bind-ed25519-forwarding", bind(hostKey: host, signature: sig, forwarding: true))
    try write("session-bind-ed25519-twice", bind(hostKey: host, signature: sig, forwarding: true) + bind(hostKey: host, signature: sig, forwarding: true), selector: 5)
    let other = bind(hostKey: host, signature: s("ssh-ed25519") + s(try key.signature(for: Data("x".utf8))), forwarding: false)
    try write("session-bind-ed25519-badsig", other)
}

func ecdsaParts(_ raw: Data, _ half: Int) -> Data { s(mpint(raw.prefix(half)) + mpint(raw.suffix(half))) }

do {
    let key = P256.Signing.PrivateKey()
    let host = s("ecdsa-sha2-nistp256") + s("nistp256") + s(key.publicKey.x963Representation)
    let sig = s("ecdsa-sha2-nistp256") + ecdsaParts(try key.signature(for: sessionID).rawRepresentation, 32)
    try write("session-bind-p256", bind(hostKey: host, signature: sig, forwarding: false))
}
do {
    let key = P384.Signing.PrivateKey()
    let host = s("ecdsa-sha2-nistp384") + s("nistp384") + s(key.publicKey.x963Representation)
    let sig = s("ecdsa-sha2-nistp384") + ecdsaParts(try key.signature(for: sessionID).rawRepresentation, 48)
    try write("session-bind-p384", bind(hostKey: host, signature: sig, forwarding: true))
}
do {
    let key = P521.Signing.PrivateKey()
    let host = s("ecdsa-sha2-nistp521") + s("nistp521") + s(key.publicKey.x963Representation)
    let sig = s("ecdsa-sha2-nistp521") + ecdsaParts(try key.signature(for: sessionID).rawRepresentation, 66)
    try write("session-bind-p521", bind(hostKey: host, signature: sig, forwarding: false))
}
do {
    let key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
    let primitives = try key.publicKey.getKeyPrimitives()
    let host = s("ssh-rsa") + mpint(primitives.publicExponent) + mpint(primitives.modulus)
    let sha256 = try key.signature(for: SHA256.hash(data: sessionID), padding: .insecurePKCS1v1_5)
    let sha512 = try key.signature(for: SHA512.hash(data: sessionID), padding: .insecurePKCS1v1_5)
    try write("session-bind-rsa-sha256", bind(hostKey: host, signature: s("rsa-sha2-256") + s(sha256.rawRepresentation), forwarding: false))
    try write("session-bind-rsa-sha512", bind(hostKey: host, signature: s("rsa-sha2-512") + s(sha512.rawRepresentation), forwarding: true))
}
print("wrote ssh-agent session-bind seeds to \(out.path)")
