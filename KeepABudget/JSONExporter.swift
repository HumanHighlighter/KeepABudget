import Foundation
import SwiftData

struct TransactionExport: Codable {
    var id: UUID
    var amount: Double
    var note: String
    var date: Date
}

struct CategoryExport: Codable {
    var id: UUID
    var name: String
    var currentBalance: Double
    var goalAmount: Double
    var isRequired: Bool
    var isNetSavings: Bool
    var groupName: String?
    var monthlyContribution: Double?
    var sortOrder: Int
    var createdDate: Date
    var transactions: [TransactionExport]
}

struct IncomeEventExport: Codable {
    var id: UUID
    var totalAmount: Double
    var date: Date
    var note: String
}

struct BudgetExport: Codable {
    var exportedAt: Date
    var categories: [CategoryExport]
    var incomeEvents: [IncomeEventExport]
}

enum JSONExporter {

    static func exportFileURL() -> URL {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsURL.appendingPathComponent("KeepABudgetBackup.json")
    }

    private static let lastExportDateKey = "JSONExporter.lastExportDate"

    static func exportIfNeeded(context: ModelContext) {
        let today = Calendar.current.startOfDay(for: .now)
        if let lastExport = UserDefaults.standard.object(forKey: lastExportDateKey) as? Date,
           Calendar.current.isDate(lastExport, inSameDayAs: today) {
            return
        }
        export(context: context)
        UserDefaults.standard.set(today, forKey: lastExportDateKey)
    }

    @discardableResult
    static func export(context: ModelContext) -> Bool {
        do {
            let data = try exportData(context: context)
            try data.write(to: exportFileURL(), options: .atomic)
            return true
        } catch {
            print("JSON export failed: \(error)")
            return false
        }
    }

    /// The encoded backup as raw Data, for callers that want to save it
    /// somewhere other than the app's own Documents folder — e.g. via a
    /// system file picker, so the backup survives the app being deleted.
    static func exportData(context: ModelContext) throws -> Data {
        let categories = try context.fetch(FetchDescriptor<BudgetCategory>())
        let incomeEvents = try context.fetch(FetchDescriptor<IncomeEvent>())

        let categoryExports = categories.map { category in
            CategoryExport(
                id: category.id,
                name: category.name,
                currentBalance: category.currentBalance,
                goalAmount: category.goalAmount,
                isRequired: category.isRequired,
                isNetSavings: category.isNetSavings,
                groupName: category.groupName,
                monthlyContribution: category.monthlyContribution,
                sortOrder: category.sortOrder,
                createdDate: category.createdDate,
                transactions: category.transactions.map {
                    TransactionExport(id: $0.id, amount: $0.amount, note: $0.note, date: $0.date)
                }
            )
        }

        let incomeExports = incomeEvents.map {
            IncomeEventExport(id: $0.id, totalAmount: $0.totalAmount, date: $0.date, note: $0.note)
        }

        let export = BudgetExport(exportedAt: .now, categories: categoryExports, incomeEvents: incomeExports)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(export)
    }
}
