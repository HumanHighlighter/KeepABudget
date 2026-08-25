import SwiftUI
import SwiftData

/// Move money directly from one category to another — for reallocating
/// when one category runs low and another has extra to spare.
struct TransferView: View {
    let categories: [BudgetCategory]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var sourceID: UUID?
    @State private var destinationID: UUID?
    @State private var amountText = ""
    @State private var note = ""
    @State private var date = Date.now

    init(categories: [BudgetCategory], initialSourceID: UUID? = nil) {
        self.categories = categories
        _sourceID = State(initialValue: initialSourceID)
    }

    private var amount: Double { Double(amountText) ?? 0 }

    /// Categories with nothing in them can't be a transfer source.
    private var eligibleSources: [BudgetCategory] {
        categories.filter { $0.currentBalance > 0 }
    }

    private var sourceCategory: BudgetCategory? {
        categories.first { $0.id == sourceID }
    }

    private var destinationCategory: BudgetCategory? {
        categories.first { $0.id == destinationID }
    }

    private var exceedsSourceBalance: Bool {
        guard let source = sourceCategory else { return false }
        return amount > source.currentBalance
    }

    private var isValid: Bool {
        TransferValidation.isValid(amount: amount, sourceID: sourceID, destinationID: destinationID, sourceBalance: sourceCategory?.currentBalance ?? 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("From", selection: $sourceID) {
                        Text("Select a category").tag(UUID?.none)
                        ForEach(eligibleSources) { category in
                            Text(category.name).tag(Optional(category.id))
                        }
                    }
                    Picker("To", selection: $destinationID) {
                        Text("Select a category").tag(UUID?.none)
                        ForEach(categories) { category in
                            Text(category.name).tag(Optional(category.id))
                        }
                    }
                    if sourceID != nil && sourceID == destinationID {
                        Text("Pick two different categories.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("Categories with a $0 or negative balance aren't shown as a source — there's nothing to transfer.")
                }

                Section {
                    TextField("0.00", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("Note (optional)", text: $note)
                    DatePicker("Date", selection: $date, displayedComponents: .date)

                    if exceedsSourceBalance {
                        Text("That's more than \(sourceCategory?.name ?? "this category") has available.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if let source = sourceCategory {
                    Section {
                        Text("\(source.name) balance after transfer: \((source.currentBalance - amount).formatted(.currency(code: "USD")))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Transfer Money")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Transfer") { save() }
                        .disabled(!isValid)
                }
            }
        }
    }

    private func save() {
        guard let source = sourceCategory, let destination = destinationCategory, isValid else { return }
        BudgetEngine.transfer(amount: amount, from: source, to: destination, date: date, note: note, context: context)
        dismiss()
    }
}
