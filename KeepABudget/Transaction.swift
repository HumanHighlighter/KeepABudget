import Foundation
import SwiftData

/// A single spend (or manual adjustment) against a category.
/// Positive amount = money added, negative = money spent.
@Model
class Transaction {
    var id: UUID
    var amount: Double
    var note: String
    var date: Date
    var category: BudgetCategory?
    /// Which paycheck (if any) created this transaction — lets a whole
    /// paycheck be undone by reversing every transaction it produced.
    var incomeEvent: IncomeEvent?
    /// Shared between the two transactions a transfer creates (one negative,
    /// one positive), so editing or deleting one side can keep the other in
    /// sync instead of leaving the books unbalanced.
    var transferPairID: UUID?

    init(id: UUID = UUID(), amount: Double, note: String = "", date: Date = .now, category: BudgetCategory? = nil, incomeEvent: IncomeEvent? = nil, transferPairID: UUID? = nil) {
        self.id = id
        self.amount = amount
        self.note = note
        self.date = date
        self.category = category
        self.incomeEvent = incomeEvent
        self.transferPairID = transferPairID
    }
}
