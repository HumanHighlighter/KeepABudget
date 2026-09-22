import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.modelContext) private var context
    @Query private var allCategoriesUnsorted: [BudgetCategory]

    @State private var showingAddCategory = false
    @State private var showingAddIncome = false
    @State private var showingResetConfirmation = false
    @State private var showingTransfer = false
    @State private var showingIncomeHistory = false
    @State private var showingRecurringExpenses = false
    @State private var lastExportMessage: String? = nil
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("ContentView.sortOption") private var sortOptionRaw: String = CategorySortOption.manual.rawValue

    // Delete flow
    @State private var categoryPendingDeletion: BudgetCategory? = nil
    @State private var showingDeleteConfirmation = false
    @State private var showingNetSavingsDeleteAlert = false

    // Import flow state
    @State private var showingFileImporter = false
    @State private var pendingImportURL: URL? = nil
    @State private var showingImportModeChoice = false
    @State private var importResultMessage: String? = nil
    @State private var showingImportResultAlert = false
    @State private var importErrorMessage: String? = nil
    @State private var showingImportErrorAlert = false

    // Save-outside-the-app export flow
    @State private var showingFileExporter = false
    @State private var exportDocument: BackupDocument? = nil
    @State private var showingExportConfirmation = false
    @State private var exportConfirmationMessage = ""

    private var sortOption: CategorySortOption {
        CategorySortOption(rawValue: sortOptionRaw) ?? .manual
    }

    private var netSavingsCategory: BudgetCategory? {
        allCategoriesUnsorted.first { $0.isNetSavings }
    }

    private var spendingCategories: [BudgetCategory] {
        allCategoriesUnsorted.filter { !$0.isNetSavings }
    }

    /// Group name -> categories in that group, sorted. nil key means ungrouped.
    private var groupedCategories: [(name: String?, categories: [BudgetCategory])] {
        let sorted = CategorySorter.sort(spendingCategories, by: sortOption)
        let hasAnyGroups = spendingCategories.contains { $0.groupName != nil }
        guard hasAnyGroups else {
            return [(nil, sorted)]
        }
        var groups: [String: [BudgetCategory]] = [:]
        var ungrouped: [BudgetCategory] = []
        for category in sorted {
            if let group = category.groupName, !group.isEmpty {
                groups[group, default: []].append(category)
            } else {
                ungrouped.append(category)
            }
        }
        var result: [(String?, [BudgetCategory])] = groups.keys.sorted().map { ($0, groups[$0]!) }
        if !ungrouped.isEmpty {
            result.append(("Ungrouped", ungrouped))
        }
        return result
    }

    var body: some View {
        NavigationStack {
            listWithSheetsAndFileHandling
                .navigationTitle("Budget")
                .navigationDestination(for: BudgetCategory.self) { category in
                    CategoryDetailView(category: category, allCategories: allCategoriesUnsorted)
                }
                .toolbar { toolbarContent }
                .modifier(FileAlertsModifier(
                    showingExportConfirmation: $showingExportConfirmation,
                    exportConfirmationMessage: exportConfirmationMessage,
                    showingImportResultAlert: $showingImportResultAlert,
                    importResultMessage: importResultMessage,
                    showingImportErrorAlert: $showingImportErrorAlert,
                    importErrorMessage: importErrorMessage
                ))
                .modifier(CategoryAlertsModifier(
                    showingResetConfirmation: $showingResetConfirmation,
                    onReset: resetAllData,
                    showingNetSavingsDeleteAlert: $showingNetSavingsDeleteAlert,
                    showingDeleteConfirmation: $showingDeleteConfirmation,
                    categoryPendingDeletionName: categoryPendingDeletion?.name,
                    deleteConfirmationMessageText: deleteConfirmationMessageText,
                    onCancelDelete: { categoryPendingDeletion = nil },
                    onConfirmDelete: confirmDelete
                ))
                .onAppear {
                    BudgetEngine.ensureNetSavingsExists(categories: allCategoriesUnsorted, context: context)
                    runForegroundMaintenance()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        runForegroundMaintenance()
                    }
                }
        }
    }

    /// Just the List content plus every .sheet/.fileExporter/.fileImporter/
    /// .confirmationDialog — kept separate from body so each stage of the
    /// modifier chain is small enough for the type-checker to solve quickly.
    private var listWithSheetsAndFileHandling: some View {
        List {
            summarySection
            overspendingSection
            netSavingsSection
            categoryGroupSections
            lastExportSection
        }
        .sheet(isPresented: $showingAddCategory) {
            AddCategoryView()
        }
        .sheet(isPresented: $showingAddIncome) {
            AddIncomeView(categories: allCategoriesUnsorted)
        }
        .sheet(isPresented: $showingTransfer) {
            TransferView(categories: allCategoriesUnsorted)
        }
        .sheet(isPresented: $showingIncomeHistory) {
            NavigationStack {
                IncomeHistoryView(categories: allCategoriesUnsorted)
            }
        }
        .sheet(isPresented: $showingRecurringExpenses) {
            NavigationStack {
                RecurringExpensesView(categories: allCategoriesUnsorted)
            }
        }
        .fileExporter(isPresented: $showingFileExporter, document: exportDocument, contentType: .json, defaultFilename: "KeepABudgetBackup") { result in
            handleExportResult(result)
        }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.json]) { result in
            handleImportPick(result)
        }
        .confirmationDialog("Import Data", isPresented: $showingImportModeChoice, titleVisibility: .visible) {
            Button("Replace All Data", role: .destructive) { performImport(mode: .replaceAll) }
            Button("Merge with Existing Data") { performImport(mode: .merge) }
            Button("Cancel", role: .cancel) { pendingImportURL = nil }
        } message: {
            Text("Replace deletes everything first, then loads the file. Merge adds new items and skips duplicates.")
        }
    }

    private func handleExportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success:
            exportConfirmationMessage = "Backup saved."
            showingExportConfirmation = true
        case .failure(let error):
            importErrorMessage = error.localizedDescription
            showingImportErrorAlert = true
        }
    }

    private func handleImportPick(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            pendingImportURL = url
            showingImportModeChoice = true
        case .failure(let error):
            importErrorMessage = error.localizedDescription
            showingImportErrorAlert = true
        }
    }

    // MARK: - Body pieces
    // Split out of `body` because one giant List expression was too much
    // for the type-checker to handle in reasonable time.

    @ViewBuilder
    private var summarySection: some View {
        Section {
            HStack {
                Text("Total available")
                    .font(.headline)
                Spacer()
                totalAvailableText
            }
            if let age = BudgetEngine.ageOfMoneyDays(categories: allCategoriesUnsorted, context: context) {
                HStack {
                    Text("Age of Money")
                    Spacer()
                    Text("\(age) day\(age == 1 ? "" : "s")")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }

    private var totalAvailableText: some View {
        let total = BudgetEngine.totalAvailable(categories: allCategoriesUnsorted)
        return Text(total, format: .currency(code: "USD"))
            .font(.headline)
            .foregroundStyle(total < 0 ? .red : .green)
    }

    @ViewBuilder
    private var overspendingSection: some View {
        if let summary = BudgetEngine.overspendingSummary(categories: allCategoriesUnsorted) {
            Section {
                Label(
                    "\(summary.totalOverspent.formatted(.currency(code: "USD"))) overspent across \(summary.categoryCount) categor\(summary.categoryCount == 1 ? "y" : "ies")",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.red)
                .font(.subheadline)
            }
        }
    }

    @ViewBuilder
    private var netSavingsSection: some View {
        if let netSavings = netSavingsCategory {
            Section {
                NavigationLink(value: netSavings) {
                    CategoryRow(category: netSavings)
                }
            }
        }
    }

    @ViewBuilder
    private var categoryGroupSections: some View {
        ForEach(groupedCategories, id: \.name) { group in
            Section(group.name ?? "Categories") {
                ForEach(group.categories) { category in
                    NavigationLink(value: category) {
                        CategoryRow(category: category)
                    }
                }
                .onDelete { offsets in requestDelete(in: group.categories, at: offsets) }
                .onMove(perform: sortOption == .manual ? { moveCategories(in: group.categories, from: $0, to: $1) } : nil)
            }
        }
    }

    @ViewBuilder
    private var lastExportSection: some View {
        if let lastExportMessage {
            Section {
                Text(lastExportMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var deleteConfirmationMessageText: String {
        if let balance = categoryPendingDeletion?.currentBalance, balance > 0 {
            return "This category has \(balance.formatted(.currency(code: "USD"))) — it'll move to Net Savings first. No money is lost."
        } else {
            return "This can't be undone."
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarLeading) {
            Menu {
                Picker("Sort", selection: $sortOptionRaw) {
                    ForEach(CategorySortOption.allCases) { option in
                        Text(option.rawValue).tag(option.rawValue)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            EditButton()
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Button("Add Category") { showingAddCategory = true }
                Button("Add Income") { showingAddIncome = true }
                Button("Transfer Between Categories") { showingTransfer = true }
                Divider()
                Button("Income History") { showingIncomeHistory = true }
                Button("Recurring Expenses") { showingRecurringExpenses = true }
                Divider()
                Button("Export Backup Now") { runExport() }
                Button("Save Backup To...") { prepareFileExport() }
                Button("Import Backup...") { showingFileImporter = true }
                Divider()
                Button("Reset All Data", role: .destructive) { showingResetConfirmation = true }
            } label: {
                Image(systemName: "plus")
            }
        }
    }

    // MARK: - Actions

    /// Net Savings can never be deleted. Zero-balance categories delete
    /// instantly. Categories with money always ask first, then move the
    /// balance to Net Savings automatically — no picker, no way to lose it.
    private func requestDelete(in group: [BudgetCategory], at offsets: IndexSet) {
        guard let index = offsets.first else { return }
        let category = group[index]
        if category.isNetSavings {
            showingNetSavingsDeleteAlert = true
            return
        }
        if category.currentBalance > 0 {
            categoryPendingDeletion = category
            showingDeleteConfirmation = true
        } else {
            context.delete(category)
            try? context.save()
        }
    }

    private func confirmDelete() {
        guard let category = categoryPendingDeletion else { return }
        BudgetEngine.reallocateAndDelete(category: category, allocations: [], allCategories: allCategoriesUnsorted, context: context)
        categoryPendingDeletion = nil
    }

    private func moveCategories(in group: [BudgetCategory], from source: IndexSet, to destination: Int) {
        var reordered = group
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, category) in reordered.enumerated() {
            category.sortOrder = index
        }
        try? context.save()
    }

    private func resetAllData() {
        do {
            for txn in try context.fetch(FetchDescriptor<Transaction>()) {
                context.delete(txn)
            }
            for event in try context.fetch(FetchDescriptor<IncomeEvent>()) {
                context.delete(event)
            }
            for expense in try context.fetch(FetchDescriptor<RecurringExpense>()) {
                context.delete(expense)
            }
            for category in try context.fetch(FetchDescriptor<BudgetCategory>()) {
                context.delete(category)
            }
            try context.save()
        } catch {
            print("Failed to reset data: \(error)")
        }
    }

    private func runExport() {
        let succeeded = JSONExporter.export(context: context)
        updateLastExportMessage()
        exportConfirmationMessage = succeeded
            ? "Saved to Files → On My iPhone → KeepABudget. Won't survive an app deletion — use \"Save Backup To...\" for that."
            : "Something went wrong saving the backup."
        showingExportConfirmation = true
    }

    private func prepareFileExport() {
        guard let data = try? JSONExporter.exportData(context: context) else { return }
        exportDocument = BackupDocument(data: data)
        showingFileExporter = true
    }

    /// Recurring-expense catch-up and the daily backup export both touch
    /// disk and were previously run directly inside .onAppear/.onChange —
    /// i.e. synchronously, in the middle of the app-open or app-switch
    /// transition, which is exactly when a hitch is most visible. Wrapping
    /// them in a Task defers the work to the next run loop tick, after the
    /// current frame has already rendered, so the transition itself stays
    /// smooth even though the same total work still happens moments later.
    private func runForegroundMaintenance() {
        Task { @MainActor in
            RecurringExpenseEngine.processDueExpenses(context: context)
            JSONExporter.exportIfNeeded(context: context)
            updateLastExportMessage()
        }
    }

    private func updateLastExportMessage() {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        if let attributes = try? FileManager.default.attributesOfItem(atPath: JSONExporter.exportFileURL().path),
           let modified = attributes[.modificationDate] as? Date {
            lastExportMessage = "Backup last saved \(formatter.string(from: modified)) — in Files app, On My iPhone › KeepABudget"
        }
    }

    private func performImport(mode: ImportMode) {
        guard let url = pendingImportURL else { return }
        do {
            let result = try JSONImporter.importData(from: url, mode: mode, context: context)
            importResultMessage = summarize(result, mode: mode)
            showingImportResultAlert = true
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportErrorAlert = true
        }
        pendingImportURL = nil
    }

    private func summarize(_ result: ImportResult, mode: ImportMode) -> String {
        switch mode {
        case .replaceAll:
            return "Replaced all data. Imported \(result.categoriesAdded) categories, \(result.transactionsAdded) transactions, \(result.incomeEventsAdded) income events, and \(result.recurringExpensesAdded) recurring expenses."
        case .merge:
            return "Added \(result.categoriesAdded) new category(ies), matched \(result.categoriesMatched) existing one(s). Added \(result.transactionsAdded) transaction(s), skipped \(result.transactionsSkippedAsDuplicate) as duplicates. Added \(result.incomeEventsAdded) income event(s), skipped \(result.incomeEventsSkippedAsDuplicate) as duplicates. Added \(result.recurringExpensesAdded) recurring expense(s), skipped \(result.recurringExpensesSkippedAsDuplicate) as duplicates."
        }
    }
}

struct CategoryRow: View {
    let category: BudgetCategory

    private var isOverspent: Bool { category.currentBalance < 0 }

    private var balanceColor: Color {
        if isOverspent { return .red }
        if GoalProgress.isMet(currentBalance: category.currentBalance, goalAmount: category.goalAmount) == true { return .green }
        return .orange
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(category.name)
                    .font(.body)
                if category.isNetSavings {
                    Text("Net Savings")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    CategoryTierBadge(isRequired: category.isRequired)
                }
            }
            Spacer()
            if let goalLabel = GoalProgress.label(currentBalance: category.currentBalance, goalAmount: category.goalAmount) {
                Text(goalLabel)
                    .foregroundStyle(balanceColor)
            } else {
                Text(category.currentBalance, format: .currency(code: "USD"))
                    .foregroundStyle(isOverspent ? .red : .primary)
            }
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [BudgetCategory.self, Transaction.self, IncomeEvent.self], inMemory: true)
}

/// Bundles the export/import alerts into their own ViewModifier so this
/// chunk of the modifier chain type-checks as its own small, isolated
/// expression instead of adding to ContentView.body's already-large one.
private struct FileAlertsModifier: ViewModifier {
    @Binding var showingExportConfirmation: Bool
    let exportConfirmationMessage: String
    @Binding var showingImportResultAlert: Bool
    let importResultMessage: String?
    @Binding var showingImportErrorAlert: Bool
    let importErrorMessage: String?

    func body(content: Content) -> some View {
        content
            .alert("Backup Saved", isPresented: $showingExportConfirmation) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(exportConfirmationMessage)
            }
            .alert("Import Complete", isPresented: $showingImportResultAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(importResultMessage ?? "")
            }
            .alert("Import Failed", isPresented: $showingImportErrorAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(importErrorMessage ?? "")
            }
    }
}

/// Same idea as FileAlertsModifier — an isolated, separately type-checked
/// chunk for the reset/delete-related alerts.
private struct CategoryAlertsModifier: ViewModifier {
    @Binding var showingResetConfirmation: Bool
    let onReset: () -> Void
    @Binding var showingNetSavingsDeleteAlert: Bool
    @Binding var showingDeleteConfirmation: Bool
    let categoryPendingDeletionName: String?
    let deleteConfirmationMessageText: String
    let onCancelDelete: () -> Void
    let onConfirmDelete: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("Reset All Data?", isPresented: $showingResetConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Reset", role: .destructive) { onReset() }
            } message: {
                Text("Deletes every category, transaction, and income entry. Cannot be undone.")
            }
            .alert("Net Savings Can't Be Deleted", isPresented: $showingNetSavingsDeleteAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("It's required and managed automatically.")
            }
            .alert("Delete \(categoryPendingDeletionName ?? "Category")?", isPresented: $showingDeleteConfirmation) {
                Button("Cancel", role: .cancel) { onCancelDelete() }
                Button("Delete", role: .destructive) { onConfirmDelete() }
            } message: {
                Text(deleteConfirmationMessageText)
            }
    }
}
