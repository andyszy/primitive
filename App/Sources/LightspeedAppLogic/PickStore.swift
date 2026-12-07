import Foundation
import LightspeedCore
import LightspeedEngine

/// Keeps the engine's `PickMemory` on disk: loaded once, saved a moment after each pick.
/// With no file (debug runs, the self-test) it only remembers in memory.
@MainActor
public final class PickStore {
    /// ~/Library/Application Support/Lightspeed/picks.json
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lightspeed/picks.json")
    }

    public private(set) var memory: PickMemory
    private let file: URL?
    private let saveDelay: Duration
    private var pendingSave: Task<Void, Never>?

    public init(file: URL?, saveDelay: Duration = .seconds(2)) {
        self.file = file
        self.saveDelay = saveDelay
        memory = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(PickMemory.self, from: $0) }
            ?? PickMemory()
        memory.prune(now: Date())
    }

    /// The user opened `item` with `text` typed. Synthetic rows (Ask Claude, Search Google, Open
    /// URL, Reload) and empty text are not remembered.
    public func record(text: String, item: Item, now: Date = Date()) {
        guard !(item.kind == .web && item.id.source == .web) else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        memory.record(text: text, item: item, now: now)
        scheduleSave()
    }

    public func scores(for text: String, now: Date = Date()) -> LearnedScores {
        memory.scores(for: text, now: now)
    }

    private func scheduleSave() {
        guard file != nil else { return }
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes the file now (also on quit, so the last pick isn't lost).
    public func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let file, let data = try? JSONEncoder().encode(memory) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
