import Foundation

/// Reads a file picked as a private key. The pickers offer every file type, so a wrong tap can name a video:
/// the limit applies while reading, which also covers a file that reports no size.
public enum PrivateKeyFileReader {
    /// Far above any real private key (an RSA 16384 key is under 13 KB).
    public static let maxBytes = 64 * 1024

    /// Throws `CocoaError(.fileReadTooLarge)` when the file holds more than `limit` bytes.
    public static func read(from url: URL, limit: Int = maxBytes) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= limit,
            let chunk = try handle.read(upToCount: limit + 1 - data.count), !chunk.isEmpty
        {
            data.append(chunk)
        }
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return data
    }
}
