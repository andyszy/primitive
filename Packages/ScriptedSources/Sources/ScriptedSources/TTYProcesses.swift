import Darwin
import Foundation

/// The foreground process of a terminal tab.
public struct TTYInfo: Sendable, Equatable {
    public var pid: Int32
    /// Process name, e.g. "vim", "zsh", "node".
    public var name: String
    /// Working directory, when readable.
    public var cwd: String?
    public init(pid: Int32, name: String, cwd: String?) {
        self.pid = pid
        self.name = name
        self.cwd = cwd
    }

    static let shells: Set<String> = [
        "zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "csh", "nu", "login", "xonsh", "elvish",
    ]

    /// True for a shell sitting at its prompt ("-zsh" is a login shell).
    public var isShell: Bool {
        Self.shells.contains(name.hasPrefix("-") ? String(name.dropFirst()) : name)
    }
}

/// What a terminal row says, from the foreground process.
public enum TTYTitle {
    /// Title is the running command when the foreground process isn't a shell, else the cwd
    /// (`~` for home); the subtitle is the other one, then the app name.
    public static func describe(
        _ info: TTYInfo?, appName: String, home: String = NSHomeDirectory()
    ) -> (title: String?, subtitle: String, keywords: [String]) {
        guard let info else { return (nil, appName, []) }
        let cwd = info.cwd.map { abbreviate($0, home: home) }
        let command = info.isShell ? nil : info.name
        var keywords = [appName.lowercased()]
        if let command { keywords.append(command) }
        if let base = info.cwd.map({ ($0 as NSString).lastPathComponent }), !base.isEmpty, base != "/" {
            keywords.append(base)
        }
        let title = command ?? cwd
        let other = command == nil ? nil : cwd
        return (title, [other, appName].compactMap { $0 }.joined(separator: " · "), keywords)
    }

    static func abbreviate(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// Pure-Swift view of the processes on a tty (sysctl `KERN_PROC_TTY`, libproc), so terminals
/// need no AppleScript for "what is running here". Never prompts for anything.
public enum TTYProcesses {
    /// The foreground process group's leader on `tty` (e.g. "/dev/ttys003"), or nil.
    public static func foreground(tty: String) -> TTYInfo? {
        var st = stat()
        guard stat(tty, &st) == 0 else { return nil }
        let procs = list(device: st.st_rdev)
        guard let tpgid = procs.first?.kp_eproc.e_tpgid, tpgid > 0 else { return nil }
        let group = procs.filter { $0.kp_eproc.e_pgid == tpgid }
        guard
            let leader = group.first(where: { $0.kp_proc.p_pid == tpgid })
                ?? group.max(by: { $0.kp_proc.p_pid < $1.kp_proc.p_pid })
        else { return nil }
        let pid = leader.kp_proc.p_pid
        return TTYInfo(pid: pid, name: name(of: leader), cwd: cwd(of: pid))
    }

    static func list(device: dev_t) -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_TTY, Int32(bitPattern: UInt32(truncatingIfNeeded: device))]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 4)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else { return [] }
        return Array(procs.prefix(size / MemoryLayout<kinfo_proc>.stride))
    }

    static func name(of proc: kinfo_proc) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        if proc_name(proc.kp_proc.p_pid, &buf, UInt32(buf.count)) > 0 { return String(cString: buf) }
        let comm = proc.kp_proc.p_comm
        return withUnsafeBytes(of: comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func cwd(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let vip = info.pvi_cdir.vip_path
        let path = withUnsafeBytes(of: vip) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }
}
