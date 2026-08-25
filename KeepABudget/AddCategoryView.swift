import SwiftUI
import SwiftData

/// Used for both creating a new category and editing an existing one.
/// Pass categoryToEdit for edit mode; leave nil to create a new category.
///
/// There is no "This is the Net Savings category" toggle — that category is
/// auto-created and managed by the app (see BudgetEngine.ensureNetSavingsExists).
struct AddCategoryView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var existingCategories: [BudgetCategory]

    var categoryToEdit: BudgetCategory? = nil

    @State private var name: String
    @State private var goalAmountText: String
    @State private var isRequired: Bool
    @State private var groupName: String
    @State private var monthlyContributionText: String

    private var isNetSavings: Bool {
        categoryToEdit?.isNetSavings ?? false
    }

    private var isEditing: Bool { categoryToEdit != nil }
    private var goalAmount: Double { Double(goalAmountText) ?? 0 }
    private var monthlyContribution: Double? { Double(monthlyContributionText) }

    init(categoryToEdit: BudgetCategory? = nil) {
        self.categoryToEdit = categoryToEdit
        _name = State(initialValue: categoryToEdit?.name ?? "")
        _goalAmountText = State(initialValue: categoryToEdit.map { $0.goalAmount == 0 ? "" : String(format: "%.2f", $0.goalAmount) } ?? "")
        _isRequired = State(initialValue: categoryToEdit?.isRequired ?? false)
        _groupName = State(initialValue: categoryToEdit?.groupName ?? "")
        _monthlyContributionText = State(initialValue: categoryToEdit?.monthlyContribution.map { String(format: "%.2f", $0) } ?? "")
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        guard isNetSavings || goalAmount > 0 else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Category") {
                    TextField("Name (e.g. Food, Rent, Shoes Fund)", text: $name)
                    if !isNetSavings {
                        TextField("Group (optional, e.g. Bills)", text: $groupName)
                    }
                }

                if !isNetSavings {
                    Section {
                        TextField("0.00", text: $goalAmountText)
                            .keyboardType(.decimalPad)
                    } header: {
                        Text("Goal Amount")
                    } footer: {
                        Text("How much this category should hold when full. Each paycheck tops it up toward this amount, and it shows progress like \"$82 / $150\" — green once it's met.")
                    }

                    Section {
                        TextField("No cap — top up as much as possible", text: $monthlyContributionText)
                            .keyboardType(.decimalPad)
                    } header: {
                        Text("Monthly Contribution (Optional)")
                    } footer: {
                        Text("For big goals (like $2000 for a computer), cap how much this category can take from any one paycheck — e.g. $50 — so it doesn't crowd out smaller categories competing for the same leftover money.")
                    }

                    Section {
                        Toggle("Required", isOn: $isRequired)
                    } footer: {
                        Text("Required categories (rent, groceries) are topped up first from every paycheck. Optional categories (a shoe fund, hobbies) only start receiving money once every Required category's need is met.")
                    }
                }

                if isEditing && !isNetSavings {
                    Section {
                        Button("Delete Category", role: .destructive) { delete() }
                    } footer: {
                        Text("If there's money in this category, it moves to Net Savings first — nothing is lost.")
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Category" : "New Category")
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
        if let category = categoryToEdit {
            category.name = name
            if !isNetSavings {
                category.goalAmount = goalAmount
                category.isRequired = isRequired
                category.groupName = groupName.trimmingCharacters(in: .whitespaces).isEmpty ? nil : groupName
                category.monthlyContribution = monthlyContribution
            }
        } else {
            let category = BudgetCategory(
                name: name,
                goalAmount: goalAmount,
                isRequired: isRequired,
                isNetSavings: false,
                groupName: groupName.trimmingCharacters(in: .whitespaces).isEmpty ? nil : groupName,
                monthlyContribution: monthlyContribution,
                sortOrder: existingCategories.count
            )
            context.insert(category)
        }
        dismiss()
    }

    /// Money in the category (if any) moves to Net Savings first — deleting
    /// never discards a balance, per BudgetEngine.reallocateAndDelete.
    private func delete() {
        guard let category = categoryToEdit else { return }
        BudgetEngine.reallocateAndDelete(category: category, allocations: [], allCategories: existingCategories, context: context)
        dismiss()
    }
}
