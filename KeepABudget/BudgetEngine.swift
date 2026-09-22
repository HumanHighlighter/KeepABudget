import Foundation
import SwiftData

/// All the math lives here, separate from the views, so it's easy to test and reason about.
///
/// Every mutating function ends with an explicit context.save(). Without it,
/// SwiftData's in-memory relationship caches (e.g. a category's transactions
/// list) can go stale relative to other relationships pointing at the same
/// objects, which was the root cause behind a delete-category crash, an
/// intermittent blank-screen bug, and a failing undo test — all three traced
/// back to the same missing save().
enum BudgetEngine {

    @discardableResult
    static func ensureNetSavingsExists(categories: [BudgetCategory], context: ModelContext) -> BudgetCategory {
        if let existing = categories.first(where: { $0.isNetSavings }) {
            return existing
        }
        let newSavings = BudgetCategory(name: "Net Savings", goalAmount: 0, isRequired: false, isNetSavings: true, sortOrder: categories.count)
        context.insert(newSavings)
        try? context.save()
        return newSavings
    }

    /// How much more a category needs to reach its goal — capped at its
    /// monthlyContribution if one is set, so a big goal can't dominate every
    /// proportional split it's part of. Without a cap, behaves exactly as before.
    static func need(for category: BudgetCategory) -> Double {
        let remaining = max(category.goalAmount - category.currentBalance, 0)
        if let cap = category.monthlyContribution {
            return min(remaining, max(cap, 0))
        }
        return remaining
    }

    private static func fundTier(_ tier: [BudgetCategory], available: Double, date: Date, event: IncomeEvent, context: ModelContext) -> Double {
        guard available > 0, !tier.isEmpty else { return available }

        let totalNeed = tier.reduce(0) { $0 + need(for: $1) }
        guard totalNeed > 0 else { return available }

        var remaining = available
        if totalNeed <= available {
            for category in tier {
                let applied = need(for: category)
                guard applied > 0 else { continue }
                category.currentBalance += applied
                remaining -= applied
                context.insert(Transaction(amount: applied, note: "Paycheck allocation", date: date, category: category, incomeEvent: event))
            }
        } else {
            for category in tier {
                let categoryNeed = need(for: category)
                guard categoryNeed > 0 else { continue }
                let applied = available * (categoryNeed / totalNeed)
                category.currentBalance += applied
                remaining -= applied
                context.insert(Transaction(amount: applied, note: "Paycheck allocation (partial)", date: date, category: category, incomeEvent: event))
            }
            remaining = 0
        }
        return max(remaining, 0)
    }

    @discardableResult
    static func distribute(income: Double, across categories: [BudgetCategory], date: Date, note: String, savingsCutPercent: Double = 0, context: ModelContext) -> IncomeEvent {
        let event = IncomeEvent(totalAmount: income, date: date, note: note)
        context.insert(event)

        let spendingCategories = categories.filter { !$0.isNetSavings }
        let required = spendingCategories.filter { $0.isRequired }
        let optional = spendingCategories.filter { !$0.isRequired }

        var remaining = income
        remaining = fundTier(required, available: remaining, date: date, event: event, context: context)

        // Once Required is fully covered, optionally skim a percentage of
        // what's left straight to savings before Optional categories get anything.
        if remaining > 0, savingsCutPercent > 0 {
            let cut = remaining * (min(max(savingsCutPercent, 0), 100) / 100)
            if cut > 0 {
                let savingsCategory = ensureNetSavingsExists(categories: categories, context: context)
                savingsCategory.currentBalance += cut
                context.insert(Transaction(amount: cut, note: "Savings cut (\(Int(savingsCutPercent))%)", date: date, category: savingsCategory, incomeEvent: event))
                remaining -= cut
            }
        }

        remaining = fundTier(optional, available: remaining, date: date, event: event, context: context)

        if remaining > 0 {
            let savingsCategory = ensureNetSavingsExists(categories: categories, context: context)
            savingsCategory.currentBalance += remaining
            context.insert(Transaction(amount: remaining, note: "Paycheck allocation (remainder)", date: date, category: savingsCategory, incomeEvent: event))
        }
        try? context.save()
        return event
    }

    static func spend(amount: Double, from category: BudgetCategory, note: String, date: Date, context: ModelContext) {
        let txn = Transaction(amount: -abs(amount), note: note, date: date, category: category)
        context.insert(txn)
        category.currentBalance -= abs(amount)
        try? context.save()
    }

    /// Creates the two linked legs of a transfer, sharing a transferPairID so
    /// editing or deleting one side later can keep the other in sync.
    static func transfer(amount: Double, from source: BudgetCategory, to destination: BudgetCategory, date: Date, note: String, context: ModelContext) {
        let amt = abs(amount)
        let pairID = UUID()
        source.currentBalance -= amt
        destination.currentBalance += amt

        let outNote = note.isEmpty ? "Transfer to \(destination.name)" : note
        let inNote = note.isEmpty ? "Transfer from \(source.name)" : note

        context.insert(Transaction(amount: -amt, note: outNote, date: date, category: source, transferPairID: pairID))
        context.insert(Transaction(amount: amt, note: inNote, date: date, category: destination, transferPairID: pairID))
        try? context.save()
    }

    /// Deletes both legs of a transfer together (found via transferPairID),
    /// reversing each side's balance — so deleting one side can't leave the
    /// other dangling and the books unbalanced.
    static func deleteTransferPair(_ transaction: Transaction, context: ModelContext) {
        guard let pairID = transaction.transferPairID else {
            transaction.category?.currentBalance -= transaction.amount
            context.delete(transaction)
            try? context.save()
            return
        }
        let descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.transferPairID == pairID })
        let legs = (try? context.fetch(descriptor)) ?? [transaction]
        for leg in legs {
            leg.category?.currentBalance -= leg.amount
            context.delete(leg)
        }
        try? context.save()
    }

    /// Edits both legs of a transfer symmetrically — the new magnitude moves
    /// the same amount out of the source and into the destination, keeping
    /// the transfer balanced instead of only adjusting one side.
    static func editTransferPair(_ transaction: Transaction, newAmount: Double, newNote: String, newDate: Date, context: ModelContext) {
        guard let pairID = transaction.transferPairID else { return }
        let descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.transferPairID == pairID })
        guard let legs = try? context.fetch(descriptor) else { return }

        let magnitude = abs(newAmount)
        for leg in legs {
            let signedNew = leg.amount < 0 ? -magnitude : magnitude
            let delta = signedNew - leg.amount
            leg.category?.currentBalance += delta
            leg.amount = signedNew
            leg.date = newDate
        }
        // Notes can differ per side (e.g. "Transfer to X" / "Transfer from Y"),
        // so only overwrite them if the user actually typed something new.
        if !newNote.isEmpty {
            for leg in legs { leg.note = newNote }
        }
        try? context.save()
    }

    @discardableResult
    static func distributeTargeted(income: Double, targets: [(category: BudgetCategory, amount: Double)], allCategories: [BudgetCategory], date: Date, note: String, context: ModelContext) -> IncomeEvent {
        let event = IncomeEvent(totalAmount: income, date: date, note: note)
        context.insert(event)

        var remaining = income
        for target in targets {
            let applied = min(max(target.amount, 0), max(remaining, 0))
            guard applied > 0 else { continue }
            target.category.currentBalance += applied
            remaining -= applied
            context.insert(Transaction(amount: applied, note: note.isEmpty ? "One-time income" : note, date: date, category: target.category, incomeEvent: event))
        }

        if remaining > 0 {
            let savingsCategory = ensureNetSavingsExists(categories: allCategories, context: context)
            savingsCategory.currentBalance += remaining
            context.insert(Transaction(amount: remaining, note: "One-time income (remainder)", date: date, category: savingsCategory, incomeEvent: event))
        }
        try? context.save()
        return event
    }

    static func undoIncomeEvent(_ event: IncomeEvent, context: ModelContext) {
        for txn in event.transactions {
            txn.category?.currentBalance -= txn.amount
            context.delete(txn)
        }
        context.delete(event)
        try? context.save()
    }

    /// Net Savings can never be deleted — too much (ensureNetSavingsExists,
    /// remainder handling, etc.) assumes exactly one always exists.
    static func reallocateAndDelete(
        category: BudgetCategory,
        allocations: [(category: BudgetCategory, amount: Double)],
        allCategories: [BudgetCategory],
        context: ModelContext
    ) {
        guard !category.isNetSavings else { return }

        let balance = category.currentBalance
        guard balance > 0 else {
            context.delete(category)
            try? context.save()
            return
        }

        var remaining = balance
        for allocation in allocations {
            let applied = min(max(allocation.amount, 0), max(remaining, 0))
            guard applied > 0 else { continue }
            allocation.category.currentBalance += applied
            remaining -= applied
            context.insert(Transaction(amount: applied, note: "Reallocated from \(category.name)", date: .now, category: allocation.category))
        }

        if remaining > 0 {
            let others = allCategories.filter { $0.id != category.id }
            let savingsCategory = ensureNetSavingsExists(categories: others, context: context)
            savingsCategory.currentBalance += remaining
            context.insert(Transaction(amount: remaining, note: "Reallocated from \(category.name) (remainder)", date: .now, category: savingsCategory))
        }

        context.delete(category)
        try? context.save()
    }

    static func totalAvailable(categories: [BudgetCategory]) -> Double {
        categories.reduce(0) { $0 + $1.currentBalance }
    }

    /// A simplified version of YNAB's "Age of Money": roughly how many days
    /// your money sits before you spend it, estimated from total funds on
    /// hand divided by your average daily spending over the last 30 days.
    /// Returns nil if there's no spending history yet to estimate from.
    static func ageOfMoneyDays(categories: [BudgetCategory], context: ModelContext, asOf now: Date = .now) -> Int? {
        let thirtyDaysAgo = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now
        // Previously: categories.flatMap { $0.transactions }.filter { ... }
        // That faulted in every transaction ever recorded, for every
        // category, just to look at the last 30 days — and reran on every
        // ContentView redraw (adding a category, closing a sheet, etc.).
        // A predicate-based fetch pulls only the rows that matter, and gets
        // steadily cheaper relative to full history as that history grows.
        let descriptor = FetchDescriptor<Transaction>(
            predicate: #Predicate<Transaction> { txn in
                txn.amount < 0 && txn.date >= thirtyDaysAgo && txn.date <= now
            }
        )
        let recentSpending = ((try? context.fetch(descriptor)) ?? [])
            .reduce(0) { $0 + abs($1.amount) }

        guard recentSpending > 0 else { return nil }
        let dailyAverage = recentSpending / 30.0
        guard dailyAverage > 0 else { return nil }

        let total = totalAvailable(categories: categories)
        return max(Int((total / dailyAverage).rounded()), 0)
    }

    struct OverspendingSummary {
        var totalOverspent: Double
        var categoryCount: Int
    }

    /// Summarizes every category currently in the red (excluding Net
    /// Savings, which isn't a "spending" category) — nil if nothing's overspent.
    static func overspendingSummary(categories: [BudgetCategory]) -> OverspendingSummary? {
        let overspent = categories.filter { $0.currentBalance < 0 && !$0.isNetSavings }
        guard !overspent.isEmpty else { return nil }
        let total = overspent.reduce(0) { $0 + abs($1.currentBalance) }
        return OverspendingSummary(totalOverspent: total, categoryCount: overspent.count)
    }
}
