import Foundation
import SwiftData
import Testing
@testable import GotIt

struct GotItTests {
    @Test func itemRoundTripsThroughInMemoryStore() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Item.self, configurations: config)
        let context = ModelContext(container)

        let date = Date(timeIntervalSince1970: 1_000_000)
        context.insert(Item(createdAt: date))
        try context.save()

        let items = try context.fetch(FetchDescriptor<Item>())
        #expect(items.count == 1)
        #expect(items.first?.createdAt == date)
    }
}
