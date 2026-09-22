import SwiftUI
import SwiftData
import Charts

struct CategoryDetailView: View {
    @Bindable var category: BudgetCategory
    let allCategories: [BudgetCategory]
    @Environment(\.modelContext) private var context

    @State private var showingAddTransaction = false
    @State private var showingEditCategory = false
    @State private var transactionToEdit: Transaction? = nil
    @State private var showingEditTransaction = false
    @State private var showingTransfer = false

    // Previously these were computed properties, re-sorting (and, for the
    // chart, re-summing) the category's entire transaction history on
    // *every* view render — including renders triggered by unrelated state
    // changes like a sheet opening. For a category with a long history that
    // added up. Caching them and refreshing only when the transaction count
    // changes keeps the work tied to actual data changes instead of redraws.
    @State private var sortedTransactions: [Transaction] = []
    @State private var runningBalancePoints: [(date: Date, balance: Double)] = []

    private func recomputeCaches() {
        sortedTransactions = category.transactions.sorted { $0.date > $1.date }
        let chronological = category.transactions.sorted { $0.date < $1.date }
        var total = 0.0
        runningBalancePoints = chronological.map { txn in
            total += txn.amount
            return (date: txn.date, balance: total)
        }
    }

    /// 0...1 fill fraction for the progress bar — clamped so a negative
    /// balance still shows an (empty) bar instead of something nonsensical.
    private var goalFillFraction: Double? {
        guard category.goalAmount > 0 else { return nil }
        return min(max(category.currentBalance / category.goalAmount, 0), 1)
    }

    private var isOverspent: Bool { category.currentBalance < 0 }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Current balance")
                        .font(.headline)
                    Spacer()
                    if let goalLabel = GoalProgress.label(currentBalance: category.currentBalance, goalAmount: category.goalAmount) {
                        Text(goalLabel)
                            .font(.headline)
                            .foregroundStyle(balanceColor)
                    } else {
                        Text(category.currentBalance, format: .currency(code: "USD"))
                            .font(.headline)
                            .foregroundStyle(balanceColor)
                    }
                }
                if let fraction = goalFillFraction {
                    ProgressView(value: fraction)
                        .tint(balanceColor)
                }
                if isOverspent {
                    Label("Overspent", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if !category.isNetSavings {
                    CategoryTierBadge(isRequired: category.isRequired)
                }
            }

            Section {
                Button("Log Transaction") { showingAddTransaction = true }
                if category.currentBalance > 0 {
                    Button("Transfer From \(category.name)") { showingTransfer = true }
                }
            }

            if runningBalancePoints.count > 1 {
                Section("Balance over time") {
                    Chart(runningBalancePoints, id: \.date) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Balance", point.balance)
                        )
                    }
                    .frame(height: 180)
                }
            }

            Section("History (tap to edit)") {
                ForEach(sortedTransactions) { txn in
                    Button {
                        transactionToEdit = txn
                        showingEditTransaction = true
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(txn.note.isEmpty ? "Transaction" : txn.note)
                                Text(txn.date, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(txn.amount, format: .currency(code: "USD"))
                                .foregroundStyle(txn.amount < 0 ? .red : .green)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                }
            }
        }
        .navigationTitle(category.name)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Edit Category") { showingEditCategory = true }
            }
        }
        .sheet(isPresented: $showingAddTransaction) {
            AddTransactionView(category: category, allCategories: allCategories)
        }
        .sheet(isPresented: $showingEditCategory) {
            AddCategoryView(categoryToEdit: category)
        }
        .sheet(isPresented: $showingEditTransaction) {
            if let txn = transactionToEdit {
                AddTransactionView(category: category, allCategories: allCategories, transactionToEdit: txn)
            }
        }
        .sheet(isPresented: $showingTransfer) {
            TransferView(categories: allCategories, initialSourceID: category.id)
        }
        .onAppear { recomputeCaches() }
        .onChange(of: category.transactions.count) { _, _ in recomputeCaches() }
        // Editing an existing transaction's amount (not just adding/removing
        // one) changes currentBalance without changing the count, so that's
        // watched too — otherwise an edited amount wouldn't show up in the
        // history list or chart until the screen was reopened.
        .onChange(of: category.currentBalance) { _, _ in recomputeCaches() }
    }

    private var balanceColor: Color {
        if isOverspent { return .red }
        if GoalProgress.isMet(currentBalance: category.currentBalance, goalAmount: category.goalAmount) == true { return .green }
        return .orange
    }
}

/// Small badge distinguishing Required from Optional categories — a plain
/// caption felt easy to miss, so this uses a colored capsule instead.
struct CategoryTierBadge: View {
    let isRequired: Bool

    var body: some View {
        Text(isRequired ? "Required" : "Optional")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isRequired ? Color.blue.opacity(0.15) : Color.gray.opacity(0.15))
            .foregroundStyle(isRequired ? .blue : .gray)
            .clipShape(Capsule())
    }
}
