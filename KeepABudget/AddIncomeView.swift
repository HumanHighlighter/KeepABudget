import SwiftUI
import SwiftData

/// Handles both a normal paycheck (topping up Required categories first,
/// then Optional ones, per BudgetEngine.distribute) and a one-time targeted
/// amount (assigned to specific categories, remainder to Net Savings).
struct AddIncomeView: View {
    let categories: [BudgetCategory]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettingsKeys.defaultIncomeAmount) private var defaultIncomeAmount: Double = 0
    @AppStorage(AppSettingsKeys.savingsCutPercent) private var savingsCutPercent: Double = 0

    @State private var defaultAmountText: String
    @State private var useDefaultAmount: Bool
    @State private var amountText: String
    @State private var isTargeted = false
    @State private var targetAmounts: [UUID: String] = [:]
    @State private var note: String
    @State private var date: Date
    @State private var savingsCutText: String

    /// Pass these three when re-logging a paycheck after undoing it for
    /// editing — prefills the amount/note/date instead of starting blank.
    init(categories: [BudgetCategory], prefillAmount: Double? = nil, prefillNote: String = "", prefillDate: Date = .now) {
        self.categories = categories
        _useDefaultAmount = State(initialValue: prefillAmount == nil)
        _amountText = State(initialValue: prefillAmount.map { String(format: "%.2f", $0) } ?? "")
        _note = State(initialValue: prefillNote)
        _date = State(initialValue: prefillDate)
        _defaultAmountText = State(initialValue: "")
        _savingsCutText = State(initialValue: "")
    }

    private var spendingCategories: [BudgetCategory] {
        categories.filter { !$0.isNetSavings }
    }

    private var requiredCategories: [BudgetCategory] { spendingCategories.filter { $0.isRequired } }
    private var optionalCategories: [BudgetCategory] { spendingCategories.filter { !$0.isRequired } }

    private var totalAmount: Double {
        useDefaultAmount ? defaultIncomeAmount : (Double(amountText) ?? 0)
    }

    private var assignedTotal: Double {
        TargetedIncomeValidation.assignedTotal(targetAmounts)
    }

    private var remainderToSavings: Double {
        TargetedIncomeValidation.remainderToSavings(totalAmount: totalAmount, assignedTotal: assignedTotal)
    }

    private var overAssigned: Bool {
        TargetedIncomeValidation.isOverAssigned(totalAmount: totalAmount, assignedTotal: assignedTotal)
    }

    private var canSave: Bool {
        guard totalAmount > 0 else { return false }
        return isTargeted ? !overAssigned : true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("0.00", text: $defaultAmountText)
                        .keyboardType(.decimalPad)
                        .onChange(of: defaultAmountText) { _, newValue in
                            defaultIncomeAmount = Double(newValue) ?? 0
                        }
                } header: {
                    Text("Default Income")
                } footer: {
                    Text("Saved automatically — this is what gets used below whenever \"Use default amount\" is on. Editable here anytime, e.g. after a raise.")
                }

                Section("This Paycheck") {
                    Toggle("Use default amount", isOn: $useDefaultAmount)
                    if !useDefaultAmount {
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                    }
                    TextField("Note (e.g. Paycheck June 1)", text: $note)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                }

                Section {
                    TextField("0", text: $savingsCutText)
                        .keyboardType(.numberPad)
                        .onChange(of: savingsCutText) { _, newValue in
                            savingsCutPercent = min(max(Double(newValue) ?? 0, 0), 100)
                        }
                } header: {
                    Text("Savings Cut")
                } footer: {
                    Text("Once every Required category is topped up, this % of what's left goes straight to Net Savings before Optional categories get anything. 0 = off.")
                }

                Section {
                    Toggle("Assign to specific categories only", isOn: $isTargeted)
                } footer: {
                    Text(isTargeted
                        ? "This amount goes only to the categories you assign below — everything else stays untouched, with any leftover falling to Net Savings."
                        : "Required categories are topped up first, then your savings cut (if set), then Optional categories with what's left, then anything remaining goes to Net Savings.")
                }

                if isTargeted {
                    Section("Assign Amounts") {
                        ForEach(spendingCategories) { category in
                            HStack {
                                Text(category.name)
                                Spacer()
                                TextField("0.00", text: Binding(
                                    get: { targetAmounts[category.id] ?? "" },
                                    set: { targetAmounts[category.id] = $0 }
                                ))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 90)
                            }
                        }
                    }

                    Section {
                        HStack {
                            Text("Remainder to Net Savings")
                            Spacer()
                            Text(remainderToSavings, format: .currency(code: "USD"))
                                .foregroundStyle(.secondary)
                        }
                        if overAssigned {
                            Text("Assigned amounts add up to more than the total. Lower one of them.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                } else {
                    if !requiredCategories.isEmpty {
                        Section("Required (funded first)") {
                            ForEach(requiredCategories) { category in
                                categoryNeedRow(category)
                            }
                        }
                    }
                    if !optionalCategories.isEmpty {
                        Section("Optional (funded with what's left)") {
                            ForEach(optionalCategories) { category in
                                categoryNeedRow(category)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add Income")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Distribute") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear {
                defaultAmountText = defaultIncomeAmount == 0 ? "" : String(format: "%.2f", defaultIncomeAmount)
                savingsCutText = savingsCutPercent == 0 ? "" : String(format: "%.0f", savingsCutPercent)
            }
        }
    }

    private func categoryNeedRow(_ category: BudgetCategory) -> some View {
        HStack {
            Text(category.name)
            Spacer()
            Text("needs \(BudgetEngine.need(for: category).formatted(.currency(code: "USD")))")
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard canSave else { return }

        if isTargeted {
            var targets: [(category: BudgetCategory, amount: Double)] = []
            for category in spendingCategories {
                if let amount = Double(targetAmounts[category.id] ?? ""), amount > 0 {
                    targets.append((category: category, amount: amount))
                }
            }
            BudgetEngine.distributeTargeted(income: totalAmount, targets: targets, allCategories: categories, date: date, note: note, context: context)
        } else {
            BudgetEngine.distribute(income: totalAmount, across: categories, date: date, note: note, savingsCutPercent: savingsCutPercent, context: context)
        }
        dismiss()
    }
}
