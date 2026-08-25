import Foundation
import SwiftData

enum RecurringExpenseEngine {

    /// Advances a due date forward by one occurrence of the given frequency.
    static func nextDate(after date: Date, frequency: RecurringFrequency) -> Date {
        let calendar = Calendar.current
        switch frequency {
        case .weekly:
            return calendar.date(byAdding: .weekOfYear, value: 1, to: date) ?? date
        case .biweekly:
            return calendar.date(byAdding: .weekOfYear, value: 2, to: date) ?? date
        case .monthly:
            return calendar.date(byAdding: .month, value: 1, to: date) ?? date
        }
    }

    /// Processes every active recurring expense whose next due date has
    /// passed: spends it from its category and advances to the next due
    /// date. Catches up on multiple missed occurrences (e.g. the app wasn't
    /// opened for two months) up to a safety cap so a bad date can't loop forever.
    static func processDueExpenses(context: ModelContext, now: Date = .now) {
        guard let expenses = try? context.fetch(FetchDescriptor<RecurringExpense>()) else { return }

        for expense in expenses where expense.isActive {
            guard let category = expense.category else { continue }
            var safety = 0
            while expense.nextDueDate <= now && safety < 24 {
                BudgetEngine.spend(amount: expense.amount, from: category, note: expense.name, date: expense.nextDueDate, context: context)
                expense.nextDueDate = nextDate(after: expense.nextDueDate, frequency: expense.frequency)
                safety += 1
            }
        }
    }
}
