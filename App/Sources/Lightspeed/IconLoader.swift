import AppKit
import LightspeedAppLogic
import LightspeedCore
import SwiftUI

/// Loads row icons off the main thread and keeps them in memory.
final class IconLoader: @unchecked Sendable {
    static let shared = IconLoader()
    private let cache = NSCache<NSString, NSImage>()

    private func key(_ ref: LightspeedCore.ItemIcon) -> NSString { String(describing: ref) as NSString }

    func cached(_ ref: LightspeedCore.ItemIcon) -> NSImage? { cache.object(forKey: key(ref)) }

    func load(_ ref: LightspeedCore.ItemIcon) async -> NSImage? {
        if let hit = cached(ref) { return hit }
        let image = await Task.detached(priority: .userInitiated) { Self.make(ref) }.value
        if let image { cache.setObject(image, forKey: key(ref)) }
        return image
    }

    /// Warms the cache for a batch of refs (called when a snapshot lands).
    func prefetch(_ refs: some Sequence<LightspeedCore.ItemIcon>) {
        let missing = Set(refs).filter { cached($0) == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) {
            for ref in missing { _ = await self.load(ref) }
        }
    }

    private static func make(_ ref: LightspeedCore.ItemIcon) -> NSImage? {
        let ws = NSWorkspace.shared
        let image: NSImage?
        switch ref {
        case .bundleID(let id):
            image = ws.urlForApplication(withBundleIdentifier: id).map { ws.icon(forFile: $0.path) }
        case .appURL(let url):
            image = ws.icon(forFile: url.path)
        case .symbol(let name):
            image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        case .favicon:
            // Placeholder until a favicon source exists.
            image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        case .none:
            image = nil
        }
        image?.size = NSSize(width: 24, height: 24)
        return image
    }
}

struct IconView: View {
    let item: Item
    let selected: Bool
    @State private var image: NSImage?
    @State private var favicon: NSImage?

    init(item: Item, selected: Bool) {
        self.item = item
        self.selected = selected
        if case .favicon = item.icon {
            _favicon = State(initialValue: FaviconLoader.shared.cached(item))
            _image = State(initialValue: IconLoader.shared.cached(.bundleID(Self.fallbackBundleID(item))))
        } else {
            _image = State(initialValue: IconLoader.shared.cached(item.icon))
        }
    }

    /// The app icon shown until (or instead of) the site's icon: Lightspeed for its own pages.
    static func fallbackBundleID(_ item: Item) -> String {
        item.id.source == .browser ? Browser.bundleID : ChromeIntegration.bundleID
    }

    var body: some View {
        content
            .frame(width: 24, height: 24)
            .overlay(alignment: .topTrailing) {
                if let status = item.status, status != .idle {
                    StatusDot(status: status, selected: selected).offset(x: 3, y: -3)
                }
            }
            .task(id: item.id) {
                if case .favicon = item.icon {
                    if favicon == nil {
                        let src = item.id.source == .browser ? Browser.shared.faviconURL(for: item) : ChromeIntegration.source?.faviconURL(for: item)
                        favicon = await FaviconLoader.shared.load(item, faviconURL: src)
                    }
                    if favicon == nil, image == nil { image = await IconLoader.shared.load(.bundleID(Self.fallbackBundleID(item))) }
                } else if image == nil {
                    image = await IconLoader.shared.load(item.icon)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch item.icon {
        case .symbol(let name):
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(symbolBackground)
                .overlay(Image(systemName: name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white))
        case .favicon:
            // The site's icon when we have it, else Chrome's. Never waits on a fetch.
            if let favicon {
                Image(nsImage: favicon).resizable().interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .padding(2)
            } else if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(Color.gray.opacity(0.25))
            }
        case .bundleID, .appURL, .none:
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(Color.gray.opacity(0.25))
            }
        }
    }

    private var symbolBackground: Color {
        switch item.kind {
        case .session: Color(red: 0.85, green: 0.47, blue: 0.34)  // Claude orange
        case .web: Color(red: 0.45, green: 0.52, blue: 0.62)
        default: Color.gray
        }
    }
}

struct StatusDot: View {
    let status: ItemStatus
    let selected: Bool
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(fill)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(selected ? Color.accentColor : Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
            .opacity(status == .running && dim ? 0.35 : 1)
            .onAppear {
                guard status == .running else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
            }
    }

    private var fill: Color {
        switch status {
        case .waiting: selected ? .white : .accentColor
        case .running: selected ? .white.opacity(0.85) : Color(nsColor: .systemGray)
        case .idle: .clear
        }
    }
}
