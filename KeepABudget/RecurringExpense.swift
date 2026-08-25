import Foundation
import SwiftData

enum RecurringFrequency: String, CaseIterable, Identifiable, Codable {
    case weekly = "Weekly"
    case biweekly = "Every 2 Weeks"
    case monthly = "Monthly"
    var id: String { rawValue }
}

/// A recurring expense (rent, a gym membership) that automatically spends
/// from its category on a schedule, instead of you having to remember to
/// hit Spend yourself every time.
@Model
class RecurringExpense {
    var id: UUID
    var name: String
    var amount: Double
    var category: BudgetCategory?
    var frequencyRaw: String
    var nextDueDate: Date
    var isActive: Bool

    var frequency: RecurringFrequency {
        get { RecurringFrequency(rawValue: frequencyRaw) ?? .monthly }
        set { frequencyRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        name: String,
        amount: Double,
        category: BudgetCategory?,
        frequency: RecurringFrequency,
        nextDueDate: Date,
        isActive: Bool = true
    ) {
        self.id = id
        self.name = name
        self.amount = amount
        self.category = category
        self.frequencyRaw = frequency.rawValue
        self.nextDueDate = nextDueDate
        self.isActive = isActive
    }
}
