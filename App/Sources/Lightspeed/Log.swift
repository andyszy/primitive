import Foundation
import os

enum Log {
    static let subsystem = "dev.lightspeed.app"
    private static let logger = Logger(subsystem: subsystem, category: "app")
    /// Show latency intervals appear under Points of Interest in Instruments.
    static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)

    /// Unified log (`log show --predicate 'subsystem == "dev.lightspeed.app"'`) plus stderr.
    static func notice(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[Lightspeed] \(message)\n".utf8))
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[Lightspeed] ERROR \(message)\n".utf8))
    }
}
