import Foundation
import LightspeedCore

/// Turns a store snapshot into Lightspeed items. Pure; no I/O.
public struct ClaudeItemMapper: Sendable {
    public var homeDirectory: String
    public var icon: LightspeedCore.ItemIcon

    public init(homeDirectory: String = NSHomeDirectory(), icon: LightspeedCore.ItemIcon) {
        self.homeDirectory = homeDirectory
        self.icon = icon
    }

    public func items(from snapshot: ClaudeSessionSnapshot) -> [Item] {
        snapshot.sessions.map { item(for: $0, in: snapshot) }
    }

    public func item(for record: ClaudeSessionRecord, in snapshot: ClaudeSessionSnapshot) -> Item {
        let process = snapshot.live[record.sessionId]
        let status: ItemStatus?
        switch process?.status {
        case .busy?: status = .running
        case .idle?: status = snapshot.waiting.contains(record.sessionId) ? .waiting : .idle
        case nil: status = nil
        }

        let project = record.projectPath
        let folder = project.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }

        var keywords: [String] = []
        if let status { keywords.append(Self.statusWord(status)) }
        if record.kind == .cowork { keywords.append("cowork") }
        if let folder { keywords.append(folder) }
        if let branch = record.branch, !branch.isEmpty { keywords.append(branch) }
        if record.isArchived { keywords.append("archived") }

        let detailParts = [record.model, record.branch].compactMap { $0 }.filter { !$0.isEmpty }

        return Item(
            id: ItemID(source: .claude, key: record.sessionId),
            kind: .session,
            title: record.nonEmptyTitle ?? folder ?? "Untitled session",
            subtitle: project.map(abbreviate),
            detail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · "),
            keywords: keywords,
            lastUsed: record.lastUsed,
            status: status,
            isOpen: process != nil,
            icon: icon,
            bundleID: { if case .bundleID(let b) = icon { return b } else { return nil } }()
        )
    }

    public static func statusWord(_ status: ItemStatus) -> String {
        switch status {
        case .running: "running"
        case .waiting: "waiting"
        case .idle: "idle"
        }
    }

    /// `/Users/me/code/x` → `~/code/x`.
    public func abbreviate(_ path: String) -> String {
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        guard !home.isEmpty else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
