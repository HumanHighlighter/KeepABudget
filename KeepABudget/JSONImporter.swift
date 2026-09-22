import Foundation
import SwiftData

enum ImportMode {
    case replaceAll
    case merge
}

struct ImportResult {
    var categoriesAdded: Int = 0
    var categoriesMatched: Int = 0
    var transactionsAdded: Int = 0
    var transactionsSkippedAsDuplicate: Int = 0
    var incomeEventsAdded: Int = 0
    var incomeEventsSkippedAsDuplicate: Int = 0
    var recurringExpensesAdded: Int = 0
    var recurringExpensesSkippedAsDuplicate: Int = 0
}

enum JSONImporter {

    static func decode(from url: URL) throws -> BudgetExport {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BudgetExport.self, from: data)
    }

    @discardableResult
    static func importData(from url: URL, mode: ImportMode, context: ModelContext) throws -> ImportResult {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer { if didStartAccessing { url.stopAccessingSecurityScopedResource() } }

        let export = try decode(from: url)
        var result = ImportResult()

        switch mode {
        case .replaceAll:
            for txn in try context.fetch(FetchDescriptor<Transaction>()) {
                context.delete(txn)
            }
            for event in try context.fetch(FetchDescriptor<IncomeEvent>()) {
                context.delete(event)
            }
            for category in try context.fetch(FetchDescriptor<BudgetCategory>()) {
                // Deleting a category cascade-deletes its RecurringExpense
                // children too (see BudgetCategory.recurringExpenses), so
                // there's nothing extra to clean up here for those.
                context.delete(category)
            }

            // Income events are created first so the transactions rebuilt
            // below can link back to them via incomeEventID, restoring
            // paycheck traceability and "undo this paycheck" instead of
            // silently losing that link on every restore.
            var incomeEventByExportID: [UUID: IncomeEvent] = [:]
            for incomeExport in export.incomeEvents {
                let event = IncomeEvent(id: incomeExport.id, totalAmount: incomeExport.totalAmount, date: incomeExport.date, note: incomeExport.note)
                context.insert(event)
                incomeEventByExportID[incomeExport.id] = event
                result.incomeEventsAdded += 1
            }

            var categoryByExportID: [UUID: BudgetCategory] = [:]

            for categoryExport in export.categories {
                let category = BudgetCategory(
                    id: categoryExport.id,
                    name: categoryExport.name,
                    goalAmount: categoryExport.goalAmount,
                    isRequired: categoryExport.isRequired,
                    isNetSavings: categoryExport.isNetSavings,
                    groupName: categoryExport.groupName,
                    monthlyContribution: categoryExport.monthlyContribution,
                    sortOrder: categoryExport.sortOrder
                )
                category.createdDate = categoryExport.createdDate
                context.insert(category)
                categoryByExportID[categoryExport.id] = category

                for txnExport in categoryExport.transactions {
                    let linkedEvent = txnExport.incomeEventID.flatMap { incomeEventByExportID[$0] }
                    let txn = Transaction(id: txnExport.id, amount: txnExport.amount, note: txnExport.note, date: txnExport.date, category: category, incomeEvent: linkedEvent, transferPairID: txnExport.transferPairID)
                    context.insert(txn)
                }
                category.currentBalance = categoryExport.currentBalance

                result.categoriesAdded += 1
                result.transactionsAdded += categoryExport.transactions.count
            }

            for recurringExport in export.recurringExpenses {
                guard let categoryID = recurringExport.categoryID,
                      let category = categoryByExportID[categoryID] else { continue }
                let expense = RecurringExpense(
                    id: recurringExport.id,
                    name: recurringExport.name,
                    amount: recurringExport.amount,
                    category: category,
                    frequency: RecurringFrequency(rawValue: recurringExport.frequency) ?? .monthly,
                    nextDueDate: recurringExport.nextDueDate,
                    isActive: recurringExport.isActive
                )
                context.insert(expense)
                result.recurringExpensesAdded += 1
            }

        case .merge:
            let existingCategories = try context.fetch(FetchDescriptor<BudgetCategory>())
            let existingIncomeEvents = try context.fetch(FetchDescriptor<IncomeEvent>())
            let existingRecurringExpenses = try context.fetch(FetchDescriptor<RecurringExpense>())

            var existingTransactionIDs = Set(existingCategories.flatMap { $0.transactions.map(\.id) })
            var existingIncomeIDs = Set(existingIncomeEvents.map(\.id))
            var existingRecurringIDs = Set(existingRecurringExpenses.map(\.id))
            // Keyed by the *export's* category id (not the local object's id,
            // which can differ for Net Savings — see the match logic below),
            // so a recurring expense's categoryID always resolves correctly
            // whether it points at a matched or a newly created category.
            var categoryByExportID: [UUID: BudgetCategory] = [:]

            // Income events are processed first (existing ones pre-seeded,
            // new ones created here) so the transaction-matching pass below
            // can link a transaction back to its paycheck via incomeEventID —
            // whether that paycheck was already here or just got imported.
            var incomeEventByExportID: [UUID: IncomeEvent] = Dictionary(uniqueKeysWithValues: existingIncomeEvents.map { ($0.id, $0) })
            for incomeExport in export.incomeEvents {
                if existingIncomeIDs.contains(incomeExport.id) {
                    result.incomeEventsSkippedAsDuplicate += 1
                } else {
                    let event = IncomeEvent(id: incomeExport.id, totalAmount: incomeExport.totalAmount, date: incomeExport.date, note: incomeExport.note)
                    context.insert(event)
                    existingIncomeIDs.insert(incomeExport.id)
                    incomeEventByExportID[incomeExport.id] = event
                    result.incomeEventsAdded += 1
                }
            }

            for categoryExport in export.categories {
                // Net Savings is special: there must only ever be one, so it's
                // matched by its isNetSavings flag rather than id — otherwise
                // a Net Savings category auto-created on a different device
                // (different id) would import as a second, duplicate one.
                let match: BudgetCategory?
                if categoryExport.isNetSavings {
                    match = existingCategories.first(where: { $0.isNetSavings })
                } else {
                    match = existingCategories.first(where: { $0.id == categoryExport.id })
                }

                if let match {
                    result.categoriesMatched += 1
                    categoryByExportID[categoryExport.id] = match
                    for txnExport in categoryExport.transactions {
                        if existingTransactionIDs.contains(txnExport.id) {
                            result.transactionsSkippedAsDuplicate += 1
                        } else {
                            let linkedEvent = txnExport.incomeEventID.flatMap { incomeEventByExportID[$0] }
                            let txn = Transaction(id: txnExport.id, amount: txnExport.amount, note: txnExport.note, date: txnExport.date, category: match, incomeEvent: linkedEvent, transferPairID: txnExport.transferPairID)
                            context.insert(txn)
                            match.currentBalance += txnExport.amount
                            existingTransactionIDs.insert(txnExport.id)
                            result.transactionsAdded += 1
                        }
                    }
                } else {
                    let newCategory = BudgetCategory(
                        id: categoryExport.id,
                        name: categoryExport.name,
                        goalAmount: categoryExport.goalAmount,
                        isRequired: categoryExport.isRequired,
                        isNetSavings: categoryExport.isNetSavings,
                        groupName: categoryExport.groupName,
                        monthlyContribution: categoryExport.monthlyContribution,
                        sortOrder: existingCategories.count + result.categoriesAdded
                    )
                    newCategory.createdDate = categoryExport.createdDate
                    context.insert(newCategory)
                    categoryByExportID[categoryExport.id] = newCategory

                    var addedCount = 0
                    var insertedBalance = 0.0
                    for txnExport in categoryExport.transactions {
                        if existingTransactionIDs.contains(txnExport.id) {
                            result.transactionsSkippedAsDuplicate += 1
                            continue
                        }
                        let linkedEvent = txnExport.incomeEventID.flatMap { incomeEventByExportID[$0] }
                        let txn = Transaction(id: txnExport.id, amount: txnExport.amount, note: txnExport.note, date: txnExport.date, category: newCategory, incomeEvent: linkedEvent, transferPairID: txnExport.transferPairID)
                        context.insert(txn)
                        existingTransactionIDs.insert(txnExport.id)
                        insertedBalance += txnExport.amount
                        addedCount += 1
                    }
                    newCategory.currentBalance = (addedCount == categoryExport.transactions.count)
                        ? categoryExport.currentBalance
                        : insertedBalance

                    result.categoriesAdded += 1
                    result.transactionsAdded += addedCount
                }
            }

            for recurringExport in export.recurringExpenses {
                if existingRecurringIDs.contains(recurringExport.id) {
                    result.recurringExpensesSkippedAsDuplicate += 1
                    continue
                }
                guard let categoryID = recurringExport.categoryID,
                      let category = categoryByExportID[categoryID] else { continue }
                let expense = RecurringExpense(
                    id: recurringExport.id,
                    name: recurringExport.name,
                    amount: recurringExport.amount,
                    category: category,
                    frequency: RecurringFrequency(rawValue: recurringExport.frequency) ?? .monthly,
                    nextDueDate: recurringExport.nextDueDate,
                    isActive: recurringExport.isActive
                )
                context.insert(expense)
                existingRecurringIDs.insert(recurringExport.id)
                result.recurringExpensesAdded += 1
            }
        }

        return result
    }
}
