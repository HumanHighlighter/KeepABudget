import SwiftUI
import SwiftData

struct RecurringExpensesView: View {
    let categories: [BudgetCategory]
    @Environment(\.modelContext) private var context
    @Query private var expenses: [RecurringExpense]

    @State private var showingAdd = false

    var body: some View {
        List {
            ForEach(expenses) { expense in
                VStack(alignment: .leading) {
                    HStack {
                        Text(expense.name)
                        Spacer()
                        Text(expense.amount, format: .currency(code: "USD"))
                    }
                    HStack {
                        Text("\(expense.frequency.rawValue) · \(expense.category?.name ?? "No category") ")
                        Spacer()
                        Text("Next: \(expense.nextDueDate.formatted(date: .abbreviated, time: .omitted))")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        context.delete(expense)
                    }
                }
                .opacity(expense.isActive ? 1 : 0.4)
            }
        }
        .navigationTitle("Recurring Expenses")
        .overlay {
            if expenses.isEmpty {
                ContentUnavailableView("No Recurring Expenses", systemImage: "arrow.triangle.2.circlepath", description: Text("Add one for things like rent or a gym membership that come out automatically on a schedule."))
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddRecurringExpenseView(categories: categories)
        }
    }
}

struct AddRecurringExpenseView: View {
    let categories: [BudgetCategory]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var amountText = ""
    @State private var selectedCategoryID: UUID?
    @State private var frequency: RecurringFrequency = .monthly
    @State private var startDate = Date.now

    private var amount: Double { Double(amountText) ?? 0 }

    private var spendingCategories: [BudgetCategory] {
        categories.filter { !$0.isNetSavings }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && amount > 0 && selectedCategoryID != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (e.g. Rent, Gym Membership)", text: $name)
                TextField("0.00", text: $amountText)
                    .keyboardType(.decimalPad)
                Picker("Category", selection: $selectedCategoryID) {
                    Text("Select a category").tag(UUID?.none)
                    ForEach(spendingCategories) { category in
                        Text(category.name).tag(Optional(category.id))
                    }
                }
                Picker("Frequency", selection: $frequency) {
                    ForEach(RecurringFrequency.allCases) { freq in
                        Text(freq.rawValue).tag(freq)
                    }
                }
                DatePicker("First Due Date", selection: $startDate, displayedComponents: .date)
            }
            .navigationTitle("New Recurring Expense")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        guard amount > 0, let category = spendingCategories.first(where: { $0.id == selectedCategoryID }) else { return }
        let expense = RecurringExpense(name: name, amount: amount, category: category, frequency: frequency, nextDueDate: startDate)
        context.insert(expense)
        dismiss()
    }
}
