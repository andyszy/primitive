import Foundation
import LightspeedCore
import LightspeedEngine

/// Which key combination acted on a row.
public enum ActKey: Sendable, Equatable {
    /// ↵
    case primary
    /// ⌘↵
    case command
    /// ⌥↵
    case option
}

/// What the app should do for a row. Pure, so it can be tested without AppKit.
public enum ActionPlan: Sendable, Equatable {
    /// Hand the item to its owning source.
    case perform(ActionKind)
    /// Open this URL with NSWorkspace (Chrome-specific handling comes with ChromeSource).
    case openURL(URL)
    /// Nothing sensible to do (beep, keep the panel open).
    case none
}

public enum ActionPlanner {
    /// Maps an engine verb plus the key used to an action.
    ///
    /// - ↵: switchTo / resume / open / switchToOpenTab → the source's `.activate`;
    ///   goInCurrentTab / openInNewTab / searchGoogle / askClaude / reload → open the item's URL.
    /// - ⌘↵: `.openStandalone` when the source supports it, otherwise the alternate verb
    ///   (URL verbs open the URL in a new tab, i.e. the same URL for now; others fall back to ↵).
    /// - ⌥↵: `.revealInNativeNav` when supported, otherwise nothing.
    public static func plan(verb: Verb, item: Item, key: ActKey, supported: [ActionKind]) -> ActionPlan {
        switch key {
        case .primary:
            return primary(verb: verb, item: item)
        case .command:
            if supported.contains(.openStandalone) { return .perform(.openStandalone) }
            return primary(verb: alternate(of: verb), item: item)
        case .option:
            return supported.contains(.revealInNativeNav) ? .perform(.revealInNativeNav) : .none
        }
    }

    /// The verb ⌘↵ falls back to when the source has no standalone window.
    public static func alternate(of verb: Verb) -> Verb {
        switch verb {
        case .goInCurrentTab, .reload: .openInNewTab
        default: verb
        }
    }

    static func primary(verb: Verb, item: Item) -> ActionPlan {
        switch verb {
        case .switchTo, .resume, .open, .switchToOpenTab:
            return .perform(.activate)
        case .goInCurrentTab, .openInNewTab, .searchGoogle, .askClaude, .reload:
            return item.url.map(ActionPlan.openURL) ?? .none
        }
    }

    /// The ⌘↵ footer hint: nil unless ⌘↵ does something and it differs from ↵.
    public static func commandLabel(verb: Verb, item: Item, supported: [ActionKind]) -> String? {
        let alt = plan(verb: verb, item: item, key: .command, supported: supported)
        guard alt != .none, alt != plan(verb: verb, item: item, key: .primary, supported: supported) else { return nil }
        if alt == .perform(.openStandalone) { return "New Window" }
        return label(alternate(of: verb))
    }

    /// The ⌥↵ footer hint: names the app the item is shown in, or nil when unsupported.
    public static func optionLabel(item: Item, supported: [ActionKind]) -> String? {
        guard supported.contains(.revealInNativeNav) else { return nil }
        switch item.kind {
        case .session: return "Show in Claude"
        case .tab, .history, .bookmark where item.id.source == .chrome: return "Show in Chrome"
        default: return "Show in App"
        }
    }

    /// Short label for the footer and the selected row's hint.
    public static func label(_ verb: Verb) -> String {
        switch verb {
        case .switchTo: "Switch"
        case .resume: "Resume"
        case .open: "Open"
        case .goInCurrentTab: "Go"
        case .openInNewTab: "Open in New Tab"
        case .switchToOpenTab: "Switch to Open Tab"
        case .searchGoogle: "Search"
        case .askClaude: "Ask"
        case .reload: "Reload"
        }
    }
}
