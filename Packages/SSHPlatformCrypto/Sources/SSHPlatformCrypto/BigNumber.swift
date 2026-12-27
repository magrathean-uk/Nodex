// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The little arithmetic that an RSA key needs, on big-endian bytes.
enum BigNumber {
    static func significant(_ data: Data) -> [UInt8] {
        Array(data.drop(while: { $0 == 0 }))
    }

    /// For a number without leading zero bytes.
    static func bitCount(_ number: [UInt8]) -> Int {
        number.first.map { number.count * 8 - $0.leadingZeroBitCount } ?? 0
    }

    static func isOdd(_ number: [UInt8]) -> Bool {
        number.last.map { $0 & 1 == 1 } ?? false
    }

    static func decrementingOdd(_ number: [UInt8]) -> [UInt8] {
        var number = number
        if let last = number.indices.last { number[last] &= 0xfe }
        return number
    }

    /// Without leading zero bytes, for numbers without them. No branch depends on the numbers, only on their lengths.
    static func product(_ first: [UInt8], _ second: [UInt8]) -> [UInt8] {
        guard !first.isEmpty, !second.isEmpty else { return [] }
        let (first, second) = (words(first), words(second))
        var result = [UInt64](repeating: 0, count: first.count + second.count)
        for (offset, word) in first.enumerated() {
            var carry: UInt64 = 0
            for (index, other) in second.enumerated() {
                let (high, low) = word.multipliedFullWidth(by: other)
                let (sum, overflow1) = low.addingReportingOverflow(result[offset + index])
                let (total, overflow2) = sum.addingReportingOverflow(carry)
                result[offset + index] = total
                carry = high &+ (overflow1 ? 1 : 0) &+ (overflow2 ? 1 : 0)
            }
            result[offset + second.count] = carry
        }
        return bytes(result)
    }

    /// `dividend` modulo `divisor`, without leading zero bytes; nothing for a divisor of zero. The numbers are secret, so
    /// no branch and no index depends on them, only on their lengths.
    static func remainder(_ dividend: [UInt8], dividingBy divisor: [UInt8]) -> [UInt8] {
        guard divisor.contains(where: { $0 != 0 }) else { return [] }
        let divisor = words(divisor) + [0]  // one word more, for the bit that shifting moves out
        var rest = [UInt64](repeating: 0, count: divisor.count)
        var difference = rest
        for byte in dividend {
            for bit in (0..<8).reversed() {
                var carry = UInt64(byte >> bit & 1)
                for index in rest.indices {
                    let next = rest[index] >> 63
                    rest[index] = rest[index] << 1 | carry
                    carry = next
                }
                var borrow: UInt64 = 0
                for index in rest.indices {
                    let (first, overflow1) = rest[index].subtractingReportingOverflow(divisor[index])
                    let (second, overflow2) = first.subtractingReportingOverflow(borrow)
                    difference[index] = second
                    borrow = (overflow1 ? 1 : 0) | (overflow2 ? 1 : 0)
                }
                let keepRest = 0 &- borrow  // all ones when the divisor did not fit
                for index in rest.indices {
                    rest[index] = rest[index] & keepRest | difference[index] & ~keepRest
                }
            }
        }
        return bytes(rest)
    }

    private static func bytes(_ words: [UInt64]) -> [UInt8] {
        significant(Data(words.reversed().flatMap { word in (0..<8).map { UInt8(truncatingIfNeeded: word >> (56 - 8 * $0)) } }))
    }

    /// Words of 64 bits, the lowest first.
    private static func words(_ number: [UInt8]) -> [UInt64] {
        stride(from: number.count, to: 0, by: -8).map { end in
            number[max(0, end - 8)..<end].reduce(0) { $0 << 8 | UInt64($1) }
        }
    }
}
