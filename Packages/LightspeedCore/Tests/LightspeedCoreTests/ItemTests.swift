import Foundation
import Testing

@testable import LightspeedCore

@Test func itemRoundTripsThroughJSON() throws {
    let item = Item(
        id: ItemID(source: .claude, key: "local_123"),
        kind: .session,
        title: "Lightspeed launcher design",
        subtitle: "~/code/lightspeed",
        keywords: ["running"],
        lastUsed: Date(timeIntervalSince1970: 1_796_629_343),
        status: .running,
        isOpen: true,
        icon: .bundleID("com.anthropic.claudefordesktop")
    )
    let data = try JSONEncoder().encode(item)
    #expect(try JSONDecoder().decode(Item.self, from: data) == item)
    #expect(item.id.description == "claude:local_123")
}
