import Foundation

/// Pure validation/calculation logic pulled out of the view layer so it can
/// be unit tested directly, without needing to render any SwiftUI view.

enum TransferValidation {
    static func isValid(amount: Double, sourceID: UUID?, destinationID: UUID?, sourceBalance: Double) -> Bool {
        guard amount > 0, sourceID != nil, destinationID != nil, sourceID != destinationID else { return false }
        guard sourceBalance > 0 else { return false }
        return amount <= sourceBalance
    }
}

enum TargetedIncomeValidation {
    static func assignedTotal(_ targetAmounts: [UUID: String]) -> Double {
        targetAmounts.values.reduce(0) { $0 + (Double($1) ?? 0) }
    }

    static func remainderToSavings(totalAmount: Double, assignedTotal: Double) -> Double {
        max(totalAmount - assignedTotal, 0)
    }

    static func isOverAssigned(totalAmount: Double, assignedTotal: Double) -> Bool {
        assignedTotal > totalAmount
    }
}

enum CategorySortOption: String, CaseIterable, Identifiable {
    case manual = "Manual Order"
    case requiredFirst = "Required First"
    case name = "Name (A–Z)"
    case balanceHighLow = "Balance (High to Low)"
    case balanceLowHigh = "Balance (Low to High)"
    var id: String { rawValue }
}

enum CategorySorter {
    static func sort(_ categories: [BudgetCategory], by option: CategorySortOption) -> [BudgetCategory] {
        switch option {
        case .manual:
            return categories.sorted { $0.sortOrder < $1.sortOrder }
        case .requiredFirst:
            return categories.sorted { a, b in
                if a.isRequired != b.isRequired { return a.isRequired }
                return a.sortOrder < b.sortOrder
            }
        case .name:
            return categories.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .balanceHighLow:
            return categories.sorted { $0.currentBalance > $1.currentBalance }
        case .balanceLowHigh:
            return categories.sorted { $0.currentBalance < $1.currentBalance }
        }
    }
}
enum GoalProgress {
    /// true = balance meets or exceeds the goal (show green). false = still
    /// short (show red). Every category has a goal now, so this never
    /// returns nil unless the goal is zero (net savings, no cap to hit).
    static func isMet(currentBalance: Double, goalAmount: Double) -> Bool? {
        guard goalAmount > 0 else { return nil }
        return currentBalance >= goalAmount
    }

    /// "$82.00 / $150.00" — nil only when there's no meaningful goal (e.g. Net Savings).
    static func label(currentBalance: Double, goalAmount: Double) -> String? {
        guard goalAmount > 0 else { return nil }
        return "\(currentBalance.formatted(.currency(code: "USD"))) / \(goalAmount.formatted(.currency(code: "USD")))"
    }
}
