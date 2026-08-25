import SwiftUI
import SwiftData

/// The one way to log a transaction — spend or add money — for both new
/// entries and edits. Spending on a NEW entry asks for confirmation before
/// it saves (that's the "are you sure" moment for an actual purchase);
/// editing an existing transaction skips that, since the money already
/// moved and you're just correcting the record, not deciding whether to spend.
///
/// Transactions that are part of something bigger — a paycheck, or one leg
/// of a transfer — can't be edited as a lone number without breaking that
/// bigger thing, so this view detects those cases and redirects or adjusts
/// both sides accordingly instead of silently going out of balance.
struct AddTransactionView: View {
    let category: BudgetCategory
    let allCategories: [BudgetCategory]
    var transactionToEdit: Transaction? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var amountText: String
    @State private var note: String
    @State private var date: Date
    @State private var isSpend: Bool
    @State private var showingSpendConfirmation = false

    private var isEditing: Bool { transactionToEdit != nil }
    private var isPaycheckLinked: Bool { transactionToEdit?.incomeEvent != nil }
    private var isTransferLeg: Bool { transactionToEdit?.transferPairID != nil }

    private var amount: Double { Double(amountText) ?? 0 }

    init(category: BudgetCategory, allCategories: [BudgetCategory], transactionToEdit: Transaction? = nil) {
        self.category = category
        self.allCategories = allCategories
        self.transactionToEdit = transactionToEdit
        _amountText = State(initialValue: transactionToEdit.map { String(format: "%.2f", abs($0.amount)) } ?? "")
        _note = State(initialValue: transactionToEdit?.note ?? "")
        _date = State(initialValue: transactionToEdit?.date ?? .now)
        _isSpend = State(initialValue: transactionToEdit.map { $0.amount < 0 } ?? true)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isPaycheckLinked {
                    Section {
                        Text("This came from a paycheck distribution, so it can't be edited on its own — editing or undoing the whole paycheck keeps every category it touched in sync.")
                            .font(.subheadline)
                    }
                    Section {
                        NavigationLink("Go to Income History") {
                            IncomeHistoryView(categories: allCategories)
                        }
                    }
                } else {
                    if !isTransferLeg {
                        Picker("Type", selection: $isSpend) {
                            Text("Spent").tag(true)
                            Text("Added money").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }

                    TextField("0.00", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField(isTransferLeg ? "Note" : "Note (e.g. Groceries, gas)", text: $note)
                    DatePicker("Date", selection: $date, displayedComponents: .date)

                    if isTransferLeg {
                        Text("This is one side of a transfer — editing the amount adjusts both sides together so the books stay balanced.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if isEditing {
                        Section {
                            Button("Delete Transaction", role: .destructive) { delete() }
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Transaction" : "Log Transaction")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if !isPaycheckLinked {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { attemptSave() }
                            .disabled(amount <= 0)
                    }
                }
            }
            .alert("Spend \(amount.formatted(.currency(code: "USD")))?", isPresented: $showingSpendConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Confirm", role: .destructive) { save() }
            } message: {
                Text(note.isEmpty ? "This will come out of \(category.name)." : "\(note) — this will come out of \(category.name).")
            }
        }
    }

    /// Only a NEW spend asks for confirmation — editing an existing one
    /// (or a transfer leg) skips the "are you sure" step.
    private func attemptSave() {
        guard amount > 0 else { return }
        if isSpend && !isTransferLeg && !isEditing {
            showingSpendConfirmation = true
        } else {
            save()
        }
    }

    private func save() {
        guard amount > 0 else { return }

        if let txn = transactionToEdit {
            if isTransferLeg {
                BudgetEngine.editTransferPair(txn, newAmount: amount, newNote: note, newDate: date, context: context)
            } else {
                let signedAmount = isSpend ? -amount : amount
                let delta = signedAmount - txn.amount
                category.currentBalance += delta
                txn.amount = signedAmount
                txn.note = note
                txn.date = date
                try? context.save()
            }
        } else {
            let signedAmount = isSpend ? -amount : amount
            category.currentBalance += signedAmount
            let defaultNote = note.isEmpty ? (isSpend ? "Purchase" : "Manual addition") : note
            let txn = Transaction(amount: signedAmount, note: defaultNote, date: date, category: category)
            context.insert(txn)
            try? context.save()
        }
        dismiss()
    }

    private func delete() {
        guard let txn = transactionToEdit else { return }
        if isTransferLeg {
            BudgetEngine.deleteTransferPair(txn, context: context)
        } else {
            category.currentBalance -= txn.amount
            context.delete(txn)
            try? context.save()
        }
        dismiss()
    }
}
