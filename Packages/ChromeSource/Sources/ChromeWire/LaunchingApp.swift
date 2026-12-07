import Darwin
import Foundation

/// Which app started this process: the native messaging host uses it to tell the Lightspeed
/// app which Chromium browser (Chrome, Arc, Brave, …) a helper connection comes from, since
/// the extension itself can't tell them apart.
public enum LaunchingApp {
    /// The outermost `.app` in an executable path:
    /// `/Applications/Arc.app/Contents/MacOS/Arc` → `/Applications/Arc.app`.
    public static func outermostAppPath(_ path: String) -> String? {
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }

    /// `CFBundleIdentifier` from the bundle's Info.plist.
    public static func bundleID(ofAppAt path: String) -> String? {
        let plist = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["CFBundleIdentifier"] as? String
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// The bundle id of the nearest ancestor process that runs from an app bundle (the browser
    /// that started the host), looking at most three levels up. Nil when there is none.
    public static func bundleID(startingAt pid: pid_t = getppid()) -> String? {
        var pid = pid
        for _ in 0..<3 {
            if let path = executablePath(pid), let app = outermostAppPath(path), let id = bundleID(ofAppAt: app) {
                return id
            }
            guard let parent = parentPID(pid), parent > 1 else { return nil }
            pid = parent
        }
        return nil
    }
}
