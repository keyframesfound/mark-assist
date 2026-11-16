import Foundation
import SwiftData

/// A top-level class folder in the library sidebar.
@Model
final class ClassFolder {
    var id: UUID
    var name: String
    /// Hex color chosen from `MAClassPalette` (user identity, not status).
    var colorHex: String
    var sortOrder: Int
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \Assignment.classFolder)
    var assignments: [Assignment] = []

    init(
        id: UUID = UUID(),
        name: String,
        colorHex: String,
        sortOrder: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
