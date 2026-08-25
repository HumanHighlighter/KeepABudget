import SwiftUI
import SwiftData

/// Lists past paychecks/income events. Each one can be undone entirely
/// (every transaction it created gets reversed and deleted) or "edited" —
/// which undoes it, then reopens Add Income prefilled with the same
/// amount/note/date so you can correct and re-distribute.
struct IncomeHistoryView: View {
    let categories: [BudgetCategory]
    @Environment(\.modelContext) private var context
    @Query(sort: \IncomeEvent.date, order: .reverse) private var events: [IncomeEvent]

    @State private var eventPendingUndo: IncomeEvent? = nil
    @State private var showingUndoConfirmation = false

    @State private var editPrefillAmount: Double? = nil
    @State private var editPrefillNote: String = ""
    @State private var editPrefillDate: Date = .now
    @State private var showingEditSheet = false

    var body: some View {
        List {
            ForEach(events) { event in
                NavigationLink {
                    IncomeEventDetailView(
                        event: event,
                        categories: categories,
                        onEdit: { startEditing(event) },
                        onUndo: {
                            eventPendingUndo = event
                            showingUndoConfirmation = true
                        }
                    )
                } label: {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(event.totalAmount, format: .currency(code: "USD"))
                                .font(.headline)
                            Spacer()
                            Text(event.date, style: .date)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !event.note.isEmpty {
                            Text(event.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions {
                    Button("Undo", role: .destructive) {
                        eventPendingUndo = event
                        showingUndoConfirmation = true
                    }
                    Button("Edit") {
                        startEditing(event)
                    }
                    .tint(.blue)
                }
            }
        }
        .navigationTitle("Income History")
        .overlay {
            if events.isEmpty {
                ContentUnavailableView("No Income Logged Yet", systemImage: "dollarsign.circle")
            }
        }
        .alert("Undo This Paycheck?", isPresented: $showingUndoConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Undo", role: .destructive) { performUndo() }
        } message: {
            Text("This reverses every category change this paycheck made and removes it from history. This cannot be undone.")
        }
        .sheet(isPresented: $showingEditSheet) {
            AddIncomeView(categories: categories, prefillAmount: editPrefillAmount, prefillNote: editPrefillNote, prefillDate: editPrefillDate)
        }
    }

    private func performUndo() {
        guard let event = eventPendingUndo else { return }
        BudgetEngine.undoIncomeEvent(event, context: context)
        eventPendingUndo = nil
    }

    /// Captures the paycheck's values before undoing it — reading properties
    /// off an IncomeEvent after it's been deleted isn't safe.
    private func startEditing(_ event: IncomeEvent) {
        editPrefillAmount = event.totalAmount
        editPrefillNote = event.note
        editPrefillDate = event.date
        BudgetEngine.undoIncomeEvent(event, context: context)
        showingEditSheet = true
    }
}

/// Shows exactly which categories a given paycheck funded and by how much,
/// with visible Edit and Undo buttons — not just a swipe gesture, since that
/// wasn't discoverable.
struct IncomeEventDetailView: View {
    let event: IncomeEvent
    let categories: [BudgetCategory]
    let onEdit: () -> Void
    let onUndo: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var sortedTransactions: [Transaction] {
        event.transactions.sorted { ($0.category?.name ?? "") < ($1.category?.name ?? "") }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Total")
                    Spacer()
                    Text(event.totalAmount, format: .currency(code: "USD"))
                }
                if !event.note.isEmpty {
                    HStack {
                        Text("Note")
                        Spacer()
                        Text(event.note).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("Date")
                    Spacer()
                    Text(event.date, style: .date).foregroundStyle(.secondary)
                }
            }
            Section("Where It Went") {
                ForEach(sortedTransactions) { txn in
                    HStack {
                        Text(txn.category?.name ?? "Deleted Category")
                        Spacer()
                        Text(txn.amount, format: .currency(code: "USD"))
                    }
                }
            }
            Section {
                Button("Edit This Paycheck") {
                    dismiss()
                    onEdit()
                }
                Button("Undo This Paycheck", role: .destructive) {
                    dismiss()
                    onUndo()
                }
            }
        }
        .navigationTitle("Paycheck Detail")
    }
}
