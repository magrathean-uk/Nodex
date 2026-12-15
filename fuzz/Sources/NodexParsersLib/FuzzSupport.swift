// Fuzz-only glue. NOT part of the app.
//
// Nodex/Core/Utils/Logging.swift defines `Logger.ssh` (and friends) as an extension of Apple's os.Logger; the file
// reads Bundle.main, so it is not compiled here. This module re-declares the one member Parsers.swift uses.
import Foundation
import os

extension Logger {
    static let ssh = Logger(subsystem: "fuzz", category: "ssh")
}
