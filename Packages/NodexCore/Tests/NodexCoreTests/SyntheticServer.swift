import Foundation

/// A folder in the place of a server's file system. The probes look in system directories and read files such as
/// /proc/mdstat; on a developer's machine or a runner those hold whatever happens to be installed there.
enum SyntheticServer {
    /// The absolute paths of a system, apart from the two devices that hold no reading.
    private static let systemPath =
        #"(?<![A-Za-z0-9_.}/~-])/(bin|dev|etc|lib|opt|proc|run|sbin|snap|sys|usr|var)(?![A-Za-z0-9_-]|/null\b|/tcp/)"#

    /// The same command, with every system path moved below `root`. Nothing else in it changes, so its search in
    /// the system directories still runs, only in directories that a test fills.
    static func command(_ command: String, root: URL) -> String {
        command.replacingOccurrences(
            of: systemPath, with: NSRegularExpression.escapedTemplate(for: root.path) + "/$1", options: .regularExpression)
    }

    /// Creates `root` with files given by their absolute path on the server. All are executable, so that a script can
    /// be a program. `cp` writes the final copies: Linux refuses to run a file ("Text file busy") that this process
    /// holds open for writing while another test starts a child.
    static func create(_ contents: [String: String], root: URL) throws {
        let staged = root.appendingPathExtension("staged")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        for (path, text) in contents {
            let url = staged.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let copy = try Process.run(URL(fileURLWithPath: "/bin/cp"), arguments: ["-Rp", staged.path, root.path])
        copy.waitUntilExit()
        guard copy.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
