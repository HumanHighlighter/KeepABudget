import Foundation
import SwiftData

struct TransactionExport: Codable {
    var id: UUID
    var amount: Double
    var note: String
    var date: Date
    /// Which paycheck (if any) produced this transaction — preserved so a
    /// restored transaction still shows as paycheck-linked (protected from
    /// direct editing, and reversible via "undo this paycheck") instead of
    /// silently becoming an ordinary editable transaction after a restore.
    var incomeEventID: UUID?
    /// Shared with the other leg of a transfer — preserved so editing or
    /// deleting one leg after a restore still keeps the other leg in sync.
    var transferPairID: UUID?

    enum CodingKeys: String, CodingKey {
        case id, amount, note, date, incomeEventID, transferPairID
    }

    init(id: UUID, amount: Double, note: String, date: Date, incomeEventID: UUID? = nil, transferPairID: UUID? = nil) {
        self.id = id
        self.amount = amount
        self.note = note
        self.date = date
        self.incomeEventID = incomeEventID
        self.transferPairID = transferPairID
    }

    // Backward-compatible with backups made before these two fields
    // existed — a missing key decodes as nil rather than failing.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        amount = try container.decode(Double.self, forKey: .amount)
        note = try container.decode(String.self, forKey: .note)
        date = try container.decode(Date.self, forKey: .date)
        incomeEventID = try container.decodeIfPresent(UUID.self, forKey: .incomeEventID)
        transferPairID = try container.decodeIfPresent(UUID.self, forKey: .transferPairID)
    }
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

struct RecurringExpenseExport: Codable {
    var id: UUID
    var name: String
    var amount: Double
    var categoryID: UUID?
    var frequency: String
    var nextDueDate: Date
    var isActive: Bool
}

struct BudgetExport: Codable {
    var exportedAt: Date
    var categories: [CategoryExport]
    var incomeEvents: [IncomeEventExport]
    var recurringExpenses: [RecurringExpenseExport]

    enum CodingKeys: String, CodingKey {
        case exportedAt, categories, incomeEvents, recurringExpenses
    }

    init(exportedAt: Date, categories: [CategoryExport], incomeEvents: [IncomeEventExport], recurringExpenses: [RecurringExpenseExport]) {
        self.exportedAt = exportedAt
        self.categories = categories
        self.incomeEvents = incomeEvents
        self.recurringExpenses = recurringExpenses
    }

    // Custom decoding so backups made before this field existed (no
    // "recurringExpenses" key at all) still import cleanly instead of
    // failing to decode — they just come in with none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        categories = try container.decode([CategoryExport].self, forKey: .categories)
        incomeEvents = try container.decode([IncomeEventExport].self, forKey: .incomeEvents)
        recurringExpenses = try container.decodeIfPresent([RecurringExpenseExport].self, forKey: .recurringExpenses) ?? []
    }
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
        let recurringExpenses = try context.fetch(FetchDescriptor<RecurringExpense>())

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
                    TransactionExport(id: $0.id, amount: $0.amount, note: $0.note, date: $0.date, incomeEventID: $0.incomeEvent?.id, transferPairID: $0.transferPairID)
                }
            )
        }

        let incomeExports = incomeEvents.map {
            IncomeEventExport(id: $0.id, totalAmount: $0.totalAmount, date: $0.date, note: $0.note)
        }

        let recurringExports = recurringExpenses.map {
            RecurringExpenseExport(
                id: $0.id,
                name: $0.name,
                amount: $0.amount,
                categoryID: $0.category?.id,
                frequency: $0.frequencyRaw,
                nextDueDate: $0.nextDueDate,
                isActive: $0.isActive
            )
        }

        let export = BudgetExport(exportedAt: .now, categories: categoryExports, incomeEvents: incomeExports, recurringExpenses: recurringExports)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(export)
    }
}
