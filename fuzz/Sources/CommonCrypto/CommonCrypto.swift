// Fuzz-only shim. NOT part of the app.
//
// OpenSSHKeyParser.aesCTRDecrypt calls Apple's CommonCrypto (CCCryptorCreateWithMode / Update / Final) to decrypt
// the private-key section of aes128-ctr / aes192-ctr / aes256-ctr OpenSSH keys. CommonCrypto does not exist on
// Linux, so this module provides just the symbols the parser uses, implemented over swift-crypto's AES._CTR
// (big-endian 128-bit counter, the same construction OpenSSH and CommonCrypto's kCCModeOptionCTR_BE use).
import Crypto
import _CryptoExtras
import Foundation

public typealias CCOperation = UInt32
public typealias CCMode = UInt32
public typealias CCAlgorithm = UInt32
public typealias CCPadding = UInt32
public typealias CCModeOptions = UInt32
public typealias CCCryptorStatus = Int32

public let kCCSuccess: CCCryptorStatus = 0
public let kCCParamError: CCCryptorStatus = -4300
public let kCCDecrypt: Int = 1
public let kCCEncrypt: Int = 0
public let kCCModeCTR: Int = 4
public let kCCAlgorithmAES128: Int = 0
public let ccNoPadding: Int = 0
public let kCCModeOptionCTR_BE: Int = 2
public let kCCBlockSizeAES128: Int = 16

public final class CCCryptorBox {
    fileprivate let key: SymmetricKey
    fileprivate let iv: [UInt8]
    fileprivate var processed = 0

    fileprivate init(key: SymmetricKey, iv: [UInt8]) {
        self.key = key
        self.iv = iv
    }
}

public typealias CCCryptorRef = CCCryptorBox

/// 128-bit big-endian add of `blocks` to a counter block.
private func addBlocks(_ counter: [UInt8], _ blocks: Int) -> [UInt8] {
    var out = counter
    var carry = UInt64(blocks)
    var i = 15
    while carry > 0, i >= 0 {
        let sum = UInt64(out[i]) + (carry & 0xff)
        out[i] = UInt8(truncatingIfNeeded: sum)
        carry = (carry >> 8) + (sum >> 8)
        i -= 1
    }
    return out
}

public func CCCryptorCreateWithMode(
    _ op: CCOperation, _ mode: CCMode, _ alg: CCAlgorithm, _ padding: CCPadding,
    _ iv: UnsafeRawPointer?, _ key: UnsafeRawPointer?, _ keyLength: Int,
    _ tweak: UnsafeRawPointer?, _ tweakLength: Int, _ numRounds: Int32, _ options: CCModeOptions,
    _ cryptorRef: UnsafeMutablePointer<CCCryptorRef?>?
) -> CCCryptorStatus {
    guard Int(mode) == kCCModeCTR, Int(alg) == kCCAlgorithmAES128, let iv, let key, let cryptorRef,
        [16, 24, 32].contains(keyLength)
    else { return kCCParamError }
    let keyBytes = [UInt8](UnsafeRawBufferPointer(start: key, count: keyLength))
    let ivBytes = [UInt8](UnsafeRawBufferPointer(start: iv, count: 16))
    cryptorRef.pointee = CCCryptorBox(key: SymmetricKey(data: keyBytes), iv: ivBytes)
    return kCCSuccess
}

public func CCCryptorUpdate(
    _ cryptor: CCCryptorRef, _ dataIn: UnsafeRawPointer?, _ dataInLength: Int,
    _ dataOut: UnsafeMutableRawPointer?, _ dataOutAvailable: Int, _ dataOutMoved: UnsafeMutablePointer<Int>?
) -> CCCryptorStatus {
    guard dataInLength >= 0, dataOutAvailable >= dataInLength else { return kCCParamError }
    if dataInLength == 0 {
        dataOutMoved?.pointee = 0
        return kCCSuccess
    }
    guard let dataIn, let dataOut else { return kCCParamError }
    let skip = cryptor.processed % 16
    let counter = addBlocks(cryptor.iv, cryptor.processed / 16)
    var plain = [UInt8](repeating: 0, count: skip)
    plain.append(contentsOf: UnsafeRawBufferPointer(start: dataIn, count: dataInLength))
    guard let nonce = try? AES._CTR.Nonce(nonceBytes: counter),
        let out = try? AES._CTR.decrypt(plain, using: cryptor.key, nonce: nonce)
    else { return kCCParamError }
    let produced = Array(out.dropFirst(skip))
    guard produced.count == dataInLength else { return kCCParamError }
    produced.withUnsafeBytes { dataOut.copyMemory(from: $0.baseAddress!, byteCount: produced.count) }
    cryptor.processed += dataInLength
    dataOutMoved?.pointee = dataInLength
    return kCCSuccess
}

public func CCCryptorFinal(
    _ cryptor: CCCryptorRef, _ dataOut: UnsafeMutableRawPointer?, _ dataOutAvailable: Int,
    _ dataOutMoved: UnsafeMutablePointer<Int>?
) -> CCCryptorStatus {
    dataOutMoved?.pointee = 0
    return kCCSuccess
}

@discardableResult
public func CCCryptorRelease(_ cryptor: CCCryptorRef) -> CCCryptorStatus { kCCSuccess }
