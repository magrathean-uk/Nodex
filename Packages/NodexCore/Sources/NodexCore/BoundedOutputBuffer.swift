import Foundation

public struct BoundedOutputResult: Equatable, Sendable {
    public let text: String
    public let byteCount: Int
    public let wasTruncated: Bool
}

public struct IncrementalUTF8Decoder: Sendable {
    private var pendingBytes: [UInt8] = []

    public init() {}

    public mutating func decode(_ bytes: [UInt8]) -> String {
        pendingBytes.append(contentsOf: bytes)
        let maximumIncompleteSuffix = min(3, pendingBytes.count)

        for suffixCount in 0...maximumIncompleteSuffix {
            let end = pendingBytes.count - suffixCount
            if let text = String(bytes: pendingBytes[..<end], encoding: .utf8) {
                pendingBytes = Array(pendingBytes[end...])
                return text
            }
        }

        let text = String(decoding: pendingBytes, as: UTF8.self)
        pendingBytes.removeAll(keepingCapacity: true)
        return text
    }

    public mutating func reset() {
        pendingBytes.removeAll(keepingCapacity: true)
    }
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
        var text = String(decoding: storage, as: UTF8.self)
        if truncated {
            text += truncationMarker
        }
        return BoundedOutputResult(text: text, byteCount: storage.count, wasTruncated: truncated)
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
