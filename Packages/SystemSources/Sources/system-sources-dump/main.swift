import ApplicationServices
import Foundation
import LightspeedCore
import SystemSources

// Prints counts only. No titles, no names.
func firstSnapshot(_ source: some Source) async -> (items: [Item], ms: Double)? {
    let clock = ContinuousClock()
    let t0 = clock.now
    await source.start()
    let items: [Item]? = await withTaskGroup(of: [Item]?.self) { group in
        group.addTask {
            for await snap in source.snapshots { return snap }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(15))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
    guard let items else { return nil }
    let d = clock.now - t0
    let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    return (items, ms)
}

Task {
    let trusted = AXIsProcessTrusted()  // no prompt option
    let apps = AppsSource()
    let windows = WindowsSource()
    if let a = await firstSnapshot(apps) {
        print("apps installed+running items: \(a.items.count)")
        print("apps running (isOpen): \(a.items.filter(\.isOpen).count)")
        print("apps first snapshot ms: \(String(format: "%.1f", a.ms))")
    } else {
        print("apps: no snapshot within 15 s")
    }
    if let w = await firstSnapshot(windows) {
        let d = windows.diagnostics
        print("windows found (titled, published): \(w.items.count)")
        print("windows cg candidates: \(d.cgCandidates) (on screen: \(d.cgOnScreen))")
        print("windows ax-mapped: \(d.axWindows) (minimized: \(d.minimized))")
        print("windows needsAccessibility: \(windows.needsAccessibility)")
        print("windows first snapshot ms: \(String(format: "%.1f", w.ms))")
    } else {
        print("windows: no snapshot within 15 s")
    }
    print("accessibility trusted: \(trusted)")
    await apps.stop()
    await windows.stop()
    exit(0)
}
RunLoop.main.run()
