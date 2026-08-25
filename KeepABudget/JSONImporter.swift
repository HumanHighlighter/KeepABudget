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
                context.delete(category)
            }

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

                for txnExport in categoryExport.transactions {
                    let txn = Transaction(id: txnExport.id, amount: txnExport.amount, note: txnExport.note, date: txnExport.date, category: category)
                    context.insert(txn)
                }
                category.currentBalance = categoryExport.currentBalance

                result.categoriesAdded += 1
                result.transactionsAdded += categoryExport.transactions.count
            }

            for incomeExport in export.incomeEvents {
                let event = IncomeEvent(id: incomeExport.id, totalAmount: incomeExport.totalAmount, date: incomeExport.date, note: incomeExport.note)
                context.insert(event)
                result.incomeEventsAdded += 1
            }

        case .merge:
            let existingCategories = try context.fetch(FetchDescriptor<BudgetCategory>())
            let existingIncomeEvents = try context.fetch(FetchDescriptor<IncomeEvent>())

            var existingTransactionIDs = Set(existingCategories.flatMap { $0.transactions.map(\.id) })
            var existingIncomeIDs = Set(existingIncomeEvents.map(\.id))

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
                    for txnExport in categoryExport.transactions {
                        if existingTransactionIDs.contains(txnExport.id) {
                            result.transactionsSkippedAsDuplicate += 1
                        } else {
                            let txn = Transaction(id: txnExport.id, amount: txnExport.amount, note: txnExport.note, date: txnExport.date, category: match)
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

                    var addedCount = 0
                    var insertedBalance = 0.0
                    for txnExport in categoryExport.transactions {
                        if existingTransactionIDs.contains(txnExport.id) {
                            result.transactionsSkippedAsDuplicate += 1
                            continue
                        }
                        let txn = Transaction(id: txnExport.id, amount: txnExport.amount, note: txnExport.note, date: txnExport.date, category: newCategory)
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

            for incomeExport in export.incomeEvents {
                if existingIncomeIDs.contains(incomeExport.id) {
                    result.incomeEventsSkippedAsDuplicate += 1
                } else {
                    let event = IncomeEvent(id: incomeExport.id, totalAmount: incomeExport.totalAmount, date: incomeExport.date, note: incomeExport.note)
                    context.insert(event)
                    existingIncomeIDs.insert(incomeExport.id)
                    result.incomeEventsAdded += 1
                }
            }
        }

        return result
    }
}
