import Foundation

/// Writes the history exports. Every export of a server and period has the same file name, so one that was given up or
/// replaced must not write either: it would put older readings under the address that the later one shares.
@MainActor
public final class HistoryExporter {
    public static let shared = HistoryExporter(folder: .temporary)

    /// One file at a time. An export is cancelled before the next one of its file starts, so the latest writes last.
    private actor Writer {
        let folder: ExportFolder
        init(folder: ExportFolder) { self.folder = folder }

        func write(_ contents: Data, named name: String, serverID: UUID) throws -> URL {
            try Task.checkCancellation()
            return try folder.write(contents, named: name, serverID: serverID)
        }
    }

    private struct File: Hashable {
        let serverID: UUID
        let name: String
    }

    private let writer: Writer
    private let format: @Sendable ([HistoryObservation]) async throws -> Data
    private var running: [File: Task<URL, any Error>] = [:]

    /// `format` makes the contents of the file, away from the main actor. A test can hold it.
    public init(
        folder: ExportFolder,
        format: @escaping @Sendable ([HistoryObservation]) async throws -> Data = { Data(HistoryCSVFormatter.render($0).utf8) }
    ) {
        writer = Writer(folder: folder)
        self.format = format
    }

    /// Takes the place of a running export of the same file. Throws `CancellationError`, whatever became of the file,
    /// when the caller was cancelled or a later export took the place of this one.
    public func export(_ observations: [HistoryObservation], named name: String, serverID: UUID) async throws -> URL {
        try Task.checkCancellation()
        let file = File(serverID: serverID, name: name)
        running[file]?.cancel()
        let task = Task.detached(priority: .userInitiated) { [writer, format] in
            try await writer.write(try await format(observations), named: name, serverID: serverID)
        }
        running[file] = task
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        guard running[file] == task else { throw CancellationError() }
        running[file] = nil
        try Task.checkCancellation()
        return try result.get()
    }
}
