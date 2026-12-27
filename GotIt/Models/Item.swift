import Foundation
import SwiftData

/// Placeholder model so the container has a schema. Replace with real models.
@Model
final class Item {
    var createdAt: Date

    init(createdAt: Date = .now) {
        self.createdAt = createdAt
    }
}
