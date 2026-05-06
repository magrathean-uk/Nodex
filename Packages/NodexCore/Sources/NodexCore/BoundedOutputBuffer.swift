import Foundation

public struct BoundedOutputResult: Equatable, Sendable {
    public let text: String
    public let byteCount: Int
    public let wasTruncated: Bool
}

public struct BoundedOutputBuffer: Sendable {
    public let maxBytes: Int
    public let truncationMarker: String
    private var storage = Data()
    private var truncated = false

    public init(maxBytes: Int, truncationMarker: String? = nil) {
        self.maxBytes = max(0, maxBytes)
        self.truncationMarker = truncationMarker ?? "\n[output truncated at \(max(0, maxBytes)) bytes]"
    }

    public mutating func append(_ bytes: [UInt8]) {
        append(Data(bytes))
    }

    public mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        let remaining = maxBytes - storage.count
        guard remaining > 0 else {
            truncated = true
            return
        }
        if data.count <= remaining {
            storage.append(data)
        } else {
            storage.append(data.prefix(remaining))
            truncated = true
        }
    }

    public var byteCount: Int { storage.count }
    public var wasTruncated: Bool { truncated }

    public func result() -> BoundedOutputResult {
        let validData = validUTF8Prefix(storage)
        var text = String(data: validData, encoding: .utf8) ?? String(decoding: validData, as: UTF8.self)
        if truncated {
            text += truncationMarker
        }
        return BoundedOutputResult(text: text, byteCount: storage.count, wasTruncated: truncated)
    }

    private func validUTF8Prefix(_ data: Data) -> Data {
        if String(data: data, encoding: .utf8) != nil { return data }
        var end = data.count
        while end > 0 {
            let candidate = data.prefix(end)
            if String(data: candidate, encoding: .utf8) != nil {
                return Data(candidate)
            }
            end -= 1
        }
        return Data()
    }
}

public struct CommandStatusParser: Sendable {
    public let markerPrefix: String

    public init(markerPrefix: String = "__NODEX_STATUS__") {
        self.markerPrefix = markerPrefix
    }

    public func parse(output: String, id: String) -> (body: String, exitCode: Int)? {
        let marker = "\(markerPrefix)\(id)__"
        guard let range = output.range(of: marker, options: .backwards) else { return nil }
        let after = output[range.upperBound...]
        let statusLine = after.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let trimmed = statusLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let status = Int(trimmed), (0...255).contains(status) || status == -1 else { return nil }
        return (String(output[..<range.lowerBound]), status)
    }
}
