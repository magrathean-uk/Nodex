import Foundation

public struct NetworkStreamFrameParser: Sendable {
    private let marker: Data
    private let maxBufferedBytes: Int
    private var buffer = Data()
    public private(set) var wasTrimmed = false

    public init(marker: String, maxBufferedBytes: Int) {
        self.marker = Data(marker.utf8)
        self.maxBufferedBytes = max(1, maxBufferedBytes)
    }

    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        buffer.append(data)
        var frames: [String] = []
        while let range = buffer.range(of: marker) {
            let frame = buffer[..<range.lowerBound]
            frames.append(String(decoding: frame, as: UTF8.self))
            buffer.removeSubrange(..<range.upperBound)
        }
        if buffer.count > maxBufferedBytes {
            buffer = buffer.suffix(maxBufferedBytes)
            wasTrimmed = true
        }
        return frames
    }

    public mutating func appendString(_ string: String) -> [String] {
        append(Data(string.utf8))
    }
}
