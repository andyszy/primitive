import CoreGraphics
import Foundation

/// A CGWindowList entry that passed the launcher's filter.
public struct WindowCandidate: Sendable, Equatable {
    public var windowID: CGWindowID
    public var pid: pid_t
    public var ownerName: String?
    public var bounds: CGRect
    public var isOnScreen: Bool
}

public enum WindowFilter {
    /// Smallest window worth listing (drops palettes, tooltips, 1px helpers).
    public static let minimumSize = CGSize(width: 100, height: 50)

    /// Filters `CGWindowListCopyWindowInfo` dictionaries: layer 0, visible alpha,
    /// at least `minimumSize`, not owned by `excludingPID`, and (when given) owned by
    /// one of `allowedPIDs`. Order is preserved (front to back).
    public static func candidates(
        from info: [[String: Any]], excludingPID: pid_t, allowedPIDs: Set<pid_t>? = nil
    ) -> [WindowCandidate] {
        var out: [WindowCandidate] = []
        for d in info {
            guard let number = int(d["kCGWindowNumber"]), let pidInt = int(d["kCGWindowOwnerPID"])
            else { continue }
            let pid = pid_t(pidInt)
            if pid == excludingPID { continue }
            if let allowed = allowedPIDs, !allowed.contains(pid) { continue }
            guard int(d["kCGWindowLayer"]) == 0 else { continue }
            if let alpha = double(d["kCGWindowAlpha"]), alpha < 0.01 { continue }
            guard let b = d["kCGWindowBounds"] as? [String: Any],
                let w = double(b["Width"]), let h = double(b["Height"])
            else { continue }
            guard w >= minimumSize.width, h >= minimumSize.height else { continue }
            let rect = CGRect(
                x: double(b["X"]) ?? 0, y: double(b["Y"]) ?? 0, width: w, height: h)
            out.append(
                WindowCandidate(
                    windowID: CGWindowID(number), pid: pid,
                    ownerName: d["kCGWindowOwnerName"] as? String, bounds: rect,
                    isOnScreen: (d["kCGWindowIsOnscreen"] as? Bool) ?? false))
        }
        return out
    }

    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        return nil
    }
    private static func double(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let f = v as? CGFloat { return Double(f) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }
}
