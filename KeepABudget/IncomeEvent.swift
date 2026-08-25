import Foundation
import SwiftData

/// A paycheck (or other income) that gets distributed across categories.
@Model
class IncomeEvent {
    var id: UUID
    var totalAmount: Double
    var date: Date
    var note: String

    /// Every transaction this paycheck produced — used to undo the whole
    /// thing cleanly (reverse each transaction's effect, then delete both).
    @Relationship(deleteRule: .cascade, inverse: \Transaction.incomeEvent)
    var transactions: [Transaction] = []

    init(id: UUID = UUID(), totalAmount: Double, date: Date = .now, note: String = "") {
        self.id = id
        self.totalAmount = totalAmount
        self.date = date
        self.note = note
    }
}
