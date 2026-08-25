import Foundation
import SwiftData

/// A budget category (e.g. "Food", "Rent", "Shoes Fund") with a running balance
/// that carries forward month to month instead of resetting.
///
/// Named BudgetCategory rather than Category on purpose — Swift's Objective-C
/// interop exposes a C typedef literally named `Category`, which collides
/// anywhere this module and XCTest are imported together.
@Model
class BudgetCategory {
    var id: UUID
    var name: String
    var currentBalance: Double
    /// The amount this category should hold when "full" — drives both how
    /// much it receives from each paycheck (top-up to this amount) and the
    /// green/red progress shown in the UI. Required, not optional: the
    /// distribution algorithm needs it to know how to allocate money.
    var goalAmount: Double
    /// Required categories (rent, groceries) are funded first, in full or
    /// proportionally if a paycheck falls short. Optional categories (books,
    /// a shoe fund) only start accumulating once every Required category's
    /// need is met.
    var isRequired: Bool
    /// There's always exactly one of these — auto-created and managed by the
    /// app, not something users toggle on a category by hand.
    var isNetSavings: Bool
    /// Optional label for clustering related categories together in the list
    /// (e.g. "Bills"). Categories with no group show up ungrouped.
    var groupName: String?
    /// Optional cap on how much this category can ask for from any single
    /// paycheck, regardless of how far it is from its goal. Without this, a
    /// big goal (e.g. $2000 for a computer) dominates every proportional
    /// split it's part of, starving smaller goals (e.g. $20 for books)
    /// until it's fully funded — which could take a very long time. Setting
    /// this to, say, $50 makes the category behave like "$50/month toward
    /// $2000" instead, so it competes fairly with everything else. nil means
    /// no cap — behaves exactly as before.
    var monthlyContribution: Double?
    var sortOrder: Int
    var createdDate: Date

    @Relationship(deleteRule: .cascade, inverse: \Transaction.category)
    var transactions: [Transaction] = []

    /// Recurring expenses that spend from this category — deleted along with
    /// the category rather than left pointing at nothing.
    @Relationship(deleteRule: .cascade, inverse: \RecurringExpense.category)
    var recurringExpenses: [RecurringExpense] = []

    init(
        id: UUID = UUID(),
        name: String,
        goalAmount: Double,
        isRequired: Bool = false,
        isNetSavings: Bool = false,
        groupName: String? = nil,
        monthlyContribution: Double? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.currentBalance = 0
        self.goalAmount = goalAmount
        self.isRequired = isRequired
        self.isNetSavings = isNetSavings
        self.groupName = groupName
        self.monthlyContribution = monthlyContribution
        self.sortOrder = sortOrder
        self.createdDate = .now
    }
}
