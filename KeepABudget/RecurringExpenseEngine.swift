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

        // Applies each due occurrence directly (rather than calling
        // BudgetEngine.spend, which saves after every single call) and
        // saves once at the end. With several expenses each catching up on
        // missed occurrences, per-iteration saving meant a burst of
        // synchronous disk writes on every app launch/foreground — enough
        // to be felt as a stutter right when the app appears.
        var didProcessAny = false
        for expense in expenses where expense.isActive {
            guard let category = expense.category else { continue }
            var safety = 0
            while expense.nextDueDate <= now && safety < 24 {
                let txn = Transaction(amount: -abs(expense.amount), note: expense.name, date: expense.nextDueDate, category: category)
                context.insert(txn)
                category.currentBalance -= abs(expense.amount)
                expense.nextDueDate = nextDate(after: expense.nextDueDate, frequency: expense.frequency)
                safety += 1
                didProcessAny = true
            }
        }

        if didProcessAny {
            try? context.save()
        }
    }
}
