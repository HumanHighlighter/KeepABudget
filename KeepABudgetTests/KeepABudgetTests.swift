import XCTest
import SwiftData
@testable import KeepABudget

/// Covers BudgetEngine math (including the Required/Optional tiered
/// distribution), transaction editing, reallocation-on-delete, and JSON
/// export/import. Add this file to the KeepABudgetTests target in Xcode.
final class KeepABudgetTests: XCTestCase {

    var container: ModelContainer!
    var context: ModelContext!
    var storeURL: URL!

    override func setUpWithError() throws {
        // A temporary on-disk store (not true in-memory) because SwiftData's
        // in-memory store doesn't support the batch-delete / relationship
        // patterns this app relies on.
        let schema = Schema([BudgetCategory.self, Transaction.self, IncomeEvent.self, RecurringExpense.self])
        storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeepABudgetTests-\(UUID().uuidString).store")
        let config = ModelConfiguration(schema: schema, url: storeURL)
        container = try ModelContainer(for: schema, configurations: [config])
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        container = nil
        context = nil
        if let storeURL, FileManager.default.fileExists(atPath: storeURL.path) {
            try? FileManager.default.removeItem(at: storeURL)
        }
        storeURL = nil
    }

    // MARK: - Helpers

    @discardableResult
    private func makeCategory(_ name: String, goal: Double, required: Bool = false, isSavings: Bool = false, monthlyContribution: Double? = nil) -> BudgetCategory {
        let c = BudgetCategory(name: name, goalAmount: goal, isRequired: required, isNetSavings: isSavings, monthlyContribution: monthlyContribution)
        context.insert(c)
        return c
    }

    // MARK: - BudgetEngine.need

    func testNeedIsGoalMinusBalance() {
        let food = makeCategory("Food", goal: 100)
        food.currentBalance = 30
        XCTAssertEqual(BudgetEngine.need(for: food), 70, accuracy: 0.001)
    }

    func testNeedIsZeroWhenGoalAlreadyMetOrExceeded() {
        let food = makeCategory("Food", goal: 100)
        food.currentBalance = 100
        XCTAssertEqual(BudgetEngine.need(for: food), 0, accuracy: 0.001)

        food.currentBalance = 150
        XCTAssertEqual(BudgetEngine.need(for: food), 0, accuracy: 0.001, "Need never goes negative")
    }

    // MARK: - BudgetEngine.need — monthlyContribution cap

    func testNeedIsCappedAtMonthlyContributionWhenFarFromGoal() {
        // A $2000 computer fund shouldn't ask for its full $2000 remaining
        // need — only its capped monthly slice.
        let computer = makeCategory("Computer", goal: 2000, monthlyContribution: 50)
        XCTAssertEqual(BudgetEngine.need(for: computer), 50, accuracy: 0.001)
    }

    func testNeedIsUncappedWhenNoMonthlyContributionSet() {
        let computer = makeCategory("Computer", goal: 2000)
        XCTAssertEqual(BudgetEngine.need(for: computer), 2000, accuracy: 0.001, "No cap set — behaves exactly as before")
    }

    func testNeedRespectsWhicheverIsSmallerCapOrRemainingGoal() {
        // Only $30 left to reach the goal — shouldn't ask for the full $50 cap.
        let computer = makeCategory("Computer", goal: 2000, monthlyContribution: 50)
        computer.currentBalance = 1970
        XCTAssertEqual(BudgetEngine.need(for: computer), 30, accuracy: 0.001)
    }

    func testCappedCategoryDoesntDominateProportionalSplitWithSmallGoal() {
        // The scenario from the conversation: a $2000 computer fund and a
        // $20 books fund, both Optional, competing for $200 leftover.
        // Without a cap, computer (need 2000) would crowd out books
        // (need 20) almost entirely. With a $50 cap, they compete fairly.
        let computer = makeCategory("Computer", goal: 2000, required: false, monthlyContribution: 50)
        let books = makeCategory("Books", goal: 20, required: false)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.distribute(income: 200, across: [computer, books, savings], date: .now, note: "", context: context)

        // Total capped need = 50 + 20 = 70, available = 200 — both fully funded.
        XCTAssertEqual(computer.currentBalance, 50, accuracy: 0.001)
        XCTAssertEqual(books.currentBalance, 20, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 130, accuracy: 0.001)
    }

    // MARK: - BudgetEngine.distribute — full funding

    func testDistributeFullyFundsRequiredThenOptionalWhenThereIsEnough() {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        let food = makeCategory("Food", goal: 300, required: true)
        let books = makeCategory("Books", goal: 20, required: false)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.distribute(income: 1500, across: [rent, food, books, savings], date: .now, note: "", context: context)

        XCTAssertEqual(rent.currentBalance, 1000, accuracy: 0.001)
        XCTAssertEqual(food.currentBalance, 300, accuracy: 0.001)
        XCTAssertEqual(books.currentBalance, 20, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 180, accuracy: 0.001, "1500 - 1000 - 300 - 20 = 180 remainder")
    }

    // MARK: - BudgetEngine.distribute — required shortfall (proportional split)

    func testDistributeSplitsRequiredProportionallyWhenPaycheckFallsShort() {
        let rent = makeCategory("Rent", goal: 1500, required: true)
        let groceries = makeCategory("Groceries", goal: 400, required: true)
        let books = makeCategory("Books", goal: 20, required: false)

        BudgetEngine.distribute(income: 1000, across: [rent, groceries, books], date: .now, note: "", context: context)

        // Total required need = 1900, only 1000 available.
        // Rent: 1500/1900 * 1000 ≈ 789.47, Groceries: 400/1900 * 1000 ≈ 210.53
        XCTAssertEqual(rent.currentBalance, 1000 * (1500.0 / 1900.0), accuracy: 0.01)
        XCTAssertEqual(groceries.currentBalance, 1000 * (400.0 / 1900.0), accuracy: 0.01)
        XCTAssertEqual(books.currentBalance, 0, accuracy: 0.001, "Optional gets nothing when Required isn't even fully covered")
    }

    // MARK: - BudgetEngine.distribute — optional shortfall

    func testDistributeSplitsOptionalProportionallyWhenLeftoverFallsShort() {
        let rent = makeCategory("Rent", goal: 500, required: true)
        let books = makeCategory("Books", goal: 20, required: false)
        let hobby = makeCategory("Hobby", goal: 40, required: false)

        // 500 covers rent exactly, leaving 30 for optional (need 60 total).
        BudgetEngine.distribute(income: 530, across: [rent, books, hobby], date: .now, note: "", context: context)

        XCTAssertEqual(rent.currentBalance, 500, accuracy: 0.001)
        XCTAssertEqual(books.currentBalance, 30 * (20.0 / 60.0), accuracy: 0.01)
        XCTAssertEqual(hobby.currentBalance, 30 * (40.0 / 60.0), accuracy: 0.01)
    }

    // MARK: - BudgetEngine.distribute — top-up behavior (no double-charging)

    func testDistributeOnlyToppsUpToGoalNotBeyond() {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        rent.currentBalance = 700 // already partly funded from a previous paycheck
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.distribute(income: 1000, across: [rent, savings], date: .now, note: "", context: context)

        XCTAssertEqual(rent.currentBalance, 1000, accuracy: 0.001, "Should only take the remaining 300 need, not another full 1000")
        XCTAssertEqual(savings.currentBalance, 700, accuracy: 0.001)
    }

    func testDistributeGivesZeroToAnAlreadyFullCategory() {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        rent.currentBalance = 1000
        let food = makeCategory("Food", goal: 200, required: true)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.distribute(income: 500, across: [rent, food, savings], date: .now, note: "", context: context)

        XCTAssertEqual(rent.currentBalance, 1000, accuracy: 0.001, "Rent needs nothing more")
        XCTAssertEqual(food.currentBalance, 200, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 300, accuracy: 0.001)
    }

    func testDistributeWithNoSavingsCategoryDoesNotCrashOnRemainder() {
        let food = makeCategory("Food", goal: 10, required: true)
        BudgetEngine.distribute(income: 100, across: [food], date: .now, note: "", context: context)
        XCTAssertEqual(food.currentBalance, 10, accuracy: 0.001)
    }

    // MARK: - BudgetEngine.spend

    func testSpendReducesBalanceAndLogsNegativeTransaction() {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = 100

        BudgetEngine.spend(amount: 25, from: food, note: "Groceries", date: .now, context: context)

        XCTAssertEqual(food.currentBalance, 75, accuracy: 0.001)
        XCTAssertEqual(food.transactions.count, 1)
        XCTAssertEqual(food.transactions.first!.amount, -25, accuracy: 0.001)
    }

    func testSpendCanDriveBalanceNegative() {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = 10

        BudgetEngine.spend(amount: 50, from: food, note: "Overspent", date: .now, context: context)

        XCTAssertEqual(food.currentBalance, -40, accuracy: 0.001)
    }

    // MARK: - BudgetEngine.distributeTargeted

    func testDistributeTargetedSendsRemainderToSavings() {
        let carFund = makeCategory("Car Fund", goal: 0)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)
        let all = [carFund, savings]

        BudgetEngine.distributeTargeted(
            income: 500,
            targets: [(category: carFund, amount: 300)],
            allCategories: all,
            date: .now,
            note: "Tax refund",
            context: context
        )

        XCTAssertEqual(carFund.currentBalance, 300, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 200, accuracy: 0.001)
    }

    func testDistributeTargetedClampsOverassignment() {
        let a = makeCategory("A", goal: 0)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.distributeTargeted(
            income: 100,
            targets: [(category: a, amount: 500)],
            allCategories: [a, savings],
            date: .now,
            note: "",
            context: context
        )

        XCTAssertEqual(a.currentBalance, 100, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 0, accuracy: 0.001)
    }

    func testDistributeTargetedAutoCreatesNetSavingsWhenNoneExists() throws {
        let carFund = makeCategory("Car Fund", goal: 0)

        BudgetEngine.distributeTargeted(
            income: 500,
            targets: [(category: carFund, amount: 300)],
            allCategories: [carFund],
            date: .now,
            note: "Tax refund",
            context: context
        )

        let categories = try context.fetch(FetchDescriptor<BudgetCategory>())
        let autoSavings = categories.first { $0.isNetSavings }
        XCTAssertNotNil(autoSavings)
        XCTAssertEqual(autoSavings!.currentBalance, 200, accuracy: 0.001)
    }

    // MARK: - Total available

    func testTotalAvailableSumsAllCategoriesIncludingNegative() {
        let a = makeCategory("A", goal: 0)
        let b = makeCategory("B", goal: 0)
        a.currentBalance = 50
        b.currentBalance = -20

        XCTAssertEqual(BudgetEngine.totalAvailable(categories: [a, b]), 30, accuracy: 0.001)
    }

    // MARK: - BudgetEngine.ensureNetSavingsExists

    func testEnsureNetSavingsExistsReturnsExistingOneIfPresent() {
        let savings = makeCategory("Savings", goal: 0, isSavings: true)
        let result = BudgetEngine.ensureNetSavingsExists(categories: [savings], context: context)
        XCTAssertTrue(result === savings)
    }

    func testEnsureNetSavingsExistsCreatesOneIfMissing() throws {
        let result = BudgetEngine.ensureNetSavingsExists(categories: [], context: context)
        XCTAssertEqual(result.name, "Net Savings")
        XCTAssertTrue(result.isNetSavings)

        let all = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertEqual(all.count, 1)
    }

    // MARK: - BudgetEngine.reallocateAndDelete

    func testReallocateAndDeleteSplitsAcrossGivenAllocations() throws {
        let shoes = makeCategory("Shoes", goal: 0)
        shoes.currentBalance = 100
        let food = makeCategory("Food", goal: 0)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.reallocateAndDelete(
            category: shoes,
            allocations: [(category: food, amount: 60)],
            allCategories: [shoes, food, savings],
            context: context
        )

        XCTAssertEqual(food.currentBalance, 60, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 40, accuracy: 0.001)

        let remaining = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertFalse(remaining.contains { $0.name == "Shoes" })
    }

    func testReallocateAndDeleteWithNoAllocationsSendsEverythingToSavings() throws {
        let shoes = makeCategory("Shoes", goal: 0)
        shoes.currentBalance = 100
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.reallocateAndDelete(category: shoes, allocations: [], allCategories: [shoes, savings], context: context)

        XCTAssertEqual(savings.currentBalance, 100, accuracy: 0.001)
    }

    func testReallocateAndDeleteJustDeletesWhenBalanceIsZeroOrNegative() throws {
        let empty = makeCategory("Empty", goal: 0)
        BudgetEngine.reallocateAndDelete(category: empty, allocations: [], allCategories: [empty], context: context)

        let remaining = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertTrue(remaining.isEmpty)
    }

    func testReallocateAndDeleteAutoCreatesSavingsIfNoneExists() throws {
        let shoes = makeCategory("Shoes", goal: 0)
        shoes.currentBalance = 50

        BudgetEngine.reallocateAndDelete(category: shoes, allocations: [], allCategories: [shoes], context: context)

        let remaining = try context.fetch(FetchDescriptor<BudgetCategory>())
        let savings = remaining.first { $0.isNetSavings }
        XCTAssertNotNil(savings)
        XCTAssertEqual(savings!.currentBalance, 50, accuracy: 0.001)
    }

    // MARK: - GoalProgress

    func testGoalProgressReturnsNilWhenGoalIsZero() {
        XCTAssertNil(GoalProgress.isMet(currentBalance: 50, goalAmount: 0))
        XCTAssertNil(GoalProgress.label(currentBalance: 50, goalAmount: 0))
    }

    func testGoalProgressIsMetWhenBalanceReachesOrExceedsGoal() {
        XCTAssertEqual(GoalProgress.isMet(currentBalance: 150, goalAmount: 150), true)
        XCTAssertEqual(GoalProgress.isMet(currentBalance: 200, goalAmount: 150), true)
        XCTAssertEqual(GoalProgress.isMet(currentBalance: 82, goalAmount: 150), false)
    }

    func testGoalProgressLabelFormatsAsFraction() {
        let label = GoalProgress.label(currentBalance: 82, goalAmount: 150)
        XCTAssertEqual(label, "\(82.0.formatted(.currency(code: "USD"))) / \(150.0.formatted(.currency(code: "USD")))")
    }

    // MARK: - TransferValidation

    func testTransferValidationRequiresPositiveAmountAndTwoDistinctCategories() {
        let a = UUID()
        let b = UUID()
        XCTAssertTrue(TransferValidation.isValid(amount: 10, sourceID: a, destinationID: b, sourceBalance: 100))
        XCTAssertFalse(TransferValidation.isValid(amount: 0, sourceID: a, destinationID: b, sourceBalance: 100))
        XCTAssertFalse(TransferValidation.isValid(amount: -10, sourceID: a, destinationID: b, sourceBalance: 100))
        XCTAssertFalse(TransferValidation.isValid(amount: 10, sourceID: nil, destinationID: b, sourceBalance: 100))
        XCTAssertFalse(TransferValidation.isValid(amount: 10, sourceID: a, destinationID: nil, sourceBalance: 100))
        XCTAssertFalse(TransferValidation.isValid(amount: 10, sourceID: a, destinationID: a, sourceBalance: 100))
    }

    func testTransferValidationBlocksNegativeOrZeroSourceBalance() {
        let a = UUID()
        let b = UUID()
        XCTAssertFalse(TransferValidation.isValid(amount: 10, sourceID: a, destinationID: b, sourceBalance: 0), "Can't transfer from an empty category")
        XCTAssertFalse(TransferValidation.isValid(amount: 10, sourceID: a, destinationID: b, sourceBalance: -20), "Can't transfer from an already-negative category")
    }

    func testTransferValidationBlocksAmountExceedingSourceBalance() {
        let a = UUID()
        let b = UUID()
        XCTAssertFalse(TransferValidation.isValid(amount: 50, sourceID: a, destinationID: b, sourceBalance: 30), "Can't transfer more than the source has")
        XCTAssertTrue(TransferValidation.isValid(amount: 30, sourceID: a, destinationID: b, sourceBalance: 30), "Transferring exactly the full balance is fine")
    }

    func testTransferMovesMoneyBetweenCategories() {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 100
        car.currentBalance = 20

        BudgetEngine.transfer(amount: 30, from: food, to: car, date: .now, note: "Covering car repair", context: context)

        XCTAssertEqual(food.currentBalance, 70, accuracy: 0.001)
        XCTAssertEqual(car.currentBalance, 50, accuracy: 0.001)
        XCTAssertEqual(food.transactions.first!.amount, -30, accuracy: 0.001)
        XCTAssertEqual(car.transactions.first!.amount, 30, accuracy: 0.001)
    }

    func testTransferCanDriveSourceNegative() {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 10

        BudgetEngine.transfer(amount: 50, from: food, to: car, date: .now, note: "", context: context)

        XCTAssertEqual(food.currentBalance, -40, accuracy: 0.001)
        XCTAssertEqual(car.currentBalance, 50, accuracy: 0.001)
    }

    func testTransferDefaultNotesDescribeDirection() {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 100

        BudgetEngine.transfer(amount: 20, from: food, to: car, date: .now, note: "", context: context)

        XCTAssertEqual(food.transactions.first?.note, "Transfer to Car Fund")
        XCTAssertEqual(car.transactions.first?.note, "Transfer from Food")
    }

    func testTransferCreatesLinkedPairID() {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 100

        BudgetEngine.transfer(amount: 20, from: food, to: car, date: .now, note: "", context: context)

        let fromLeg = food.transactions.first
        let toLeg = car.transactions.first
        XCTAssertNotNil(fromLeg?.transferPairID)
        XCTAssertEqual(fromLeg?.transferPairID, toLeg?.transferPairID)
    }

    func testDeleteTransferPairRemovesBothLegsAndReversesBothBalances() throws {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 100
        car.currentBalance = 20

        BudgetEngine.transfer(amount: 30, from: food, to: car, date: .now, note: "", context: context)
        XCTAssertEqual(food.currentBalance, 70, accuracy: 0.001)
        XCTAssertEqual(car.currentBalance, 50, accuracy: 0.001)

        let fromLeg = food.transactions.first!
        BudgetEngine.deleteTransferPair(fromLeg, context: context)

        XCTAssertEqual(food.currentBalance, 100, accuracy: 0.001, "Deleting either leg should undo both sides")
        XCTAssertEqual(car.currentBalance, 20, accuracy: 0.001)

        let remaining = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertTrue(remaining.isEmpty, "Both legs should be gone")
    }

    func testDeleteTransferPairFallsBackToPlainDeleteForNonTransferTransactions() throws {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = 50
        let txn = Transaction(amount: -20, note: "Lunch", date: .now, category: food)
        context.insert(txn)
        food.currentBalance = 30

        BudgetEngine.deleteTransferPair(txn, context: context)

        XCTAssertEqual(food.currentBalance, 50, accuracy: 0.001)
        let remaining = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertTrue(remaining.isEmpty)
    }

    func testEditTransferPairAdjustsBothSidesSymmetrically() {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 100
        car.currentBalance = 20

        BudgetEngine.transfer(amount: 30, from: food, to: car, date: .now, note: "Repair", context: context)
        XCTAssertEqual(food.currentBalance, 70, accuracy: 0.001)
        XCTAssertEqual(car.currentBalance, 50, accuracy: 0.001)

        let fromLeg = food.transactions.first!
        BudgetEngine.editTransferPair(fromLeg, newAmount: 50, newNote: "", newDate: .now, context: context)

        // Transfer amount corrected from 30 to 50 — an extra 20 should move.
        XCTAssertEqual(food.currentBalance, 50, accuracy: 0.001)
        XCTAssertEqual(car.currentBalance, 70, accuracy: 0.001)
    }

    // MARK: - TargetedIncomeValidation

    func testTargetedIncomeValidationComputesRemainderAndOverassignment() {
        let id1 = UUID()
        let id2 = UUID()
        let amounts: [UUID: String] = [id1: "300", id2: "100"]

        let assigned = TargetedIncomeValidation.assignedTotal(amounts)
        XCTAssertEqual(assigned, 400, accuracy: 0.001)

        let remainder = TargetedIncomeValidation.remainderToSavings(totalAmount: 500, assignedTotal: assigned)
        XCTAssertEqual(remainder, 100, accuracy: 0.001)

        XCTAssertFalse(TargetedIncomeValidation.isOverAssigned(totalAmount: 500, assignedTotal: assigned))
        XCTAssertTrue(TargetedIncomeValidation.isOverAssigned(totalAmount: 300, assignedTotal: assigned))
    }

    func testTargetedIncomeValidationIgnoresUnparsableAmounts() {
        let amounts: [UUID: String] = [UUID(): "not a number", UUID(): "50"]
        XCTAssertEqual(TargetedIncomeValidation.assignedTotal(amounts), 50, accuracy: 0.001)
    }

    // MARK: - Transaction editing / deletion

    func testAddTransactionEditFlowLogic() {
        // Simulates what AddTransactionView.save() does when editing: undo
        // the old amount's effect, then apply the new one.
        let food = makeCategory("Food", goal: 0)
        let original = Transaction(amount: -20, note: "Lunch", date: .now, category: food)
        context.insert(original)
        food.currentBalance = -20

        let newAmount = -35.0
        let delta = newAmount - original.amount
        food.currentBalance += delta
        original.amount = newAmount

        XCTAssertEqual(food.currentBalance, -35, accuracy: 0.001)
    }

    // MARK: - Export / Import round trip

    func testExportThenReplaceImportReproducesData() throws {
        let food = makeCategory("Food", goal: 20)
        BudgetEngine.spend(amount: 15, from: food, note: "Lunch", date: .now, context: context)
        try context.save()

        let export = try JSONExporter.export(context: context)
        XCTAssertTrue(export)

        let url = JSONExporter.exportFileURL()
        let result = try JSONImporter.importData(from: url, mode: .replaceAll, context: context)

        XCTAssertEqual(result.categoriesAdded, 1)
        XCTAssertEqual(result.transactionsAdded, 1)

        let categories = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertEqual(categories.count, 1)
        XCTAssertEqual(categories.first!.currentBalance, -15, accuracy: 0.001)
        XCTAssertEqual(categories.first!.goalAmount, 20, accuracy: 0.001)
    }

    func testMergeImportSkipsDuplicateTransactionsById() throws {
        let food = makeCategory("Food", goal: 0)
        let txn = Transaction(amount: -10, note: "Coffee", date: .now, category: food)
        context.insert(txn)
        food.currentBalance = -10
        try context.save()

        _ = try JSONExporter.export(context: context)
        let url = JSONExporter.exportFileURL()

        let result = try JSONImporter.importData(from: url, mode: .merge, context: context)

        XCTAssertEqual(result.categoriesMatched, 1)
        XCTAssertEqual(result.categoriesAdded, 0)
        XCTAssertEqual(result.transactionsAdded, 0)
        XCTAssertEqual(result.transactionsSkippedAsDuplicate, 1)

        let categories = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertEqual(categories.count, 1)
        XCTAssertEqual(categories.first?.transactions.count, 1)
    }

    func testMergeImportAddsNewCategoryFromOtherDevice() throws {
        let food = makeCategory("Food", goal: 10)
        try context.save()
        _ = try JSONExporter.export(context: context)

        var export = try JSONImporter.decode(from: JSONExporter.exportFileURL())
        let travelCategory = CategoryExport(
            id: UUID(), name: "Travel", currentBalance: 40, goalAmount: 500,
            isRequired: false, isNetSavings: false, groupName: nil, monthlyContribution: nil, sortOrder: 1,
            createdDate: .now, transactions: []
        )
        export.categories.append(travelCategory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(export)
        try data.write(to: JSONExporter.exportFileURL())

        let result = try JSONImporter.importData(from: JSONExporter.exportFileURL(), mode: .merge, context: context)

        XCTAssertEqual(result.categoriesMatched, 1)
        XCTAssertEqual(result.categoriesAdded, 1)

        let categories = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertEqual(categories.count, 2)
        XCTAssertTrue(categories.contains { $0.name == "Travel" && $0.currentBalance == 40 })
        _ = food
    }

    func testResetAllDataClearsEverything() throws {
        let food = makeCategory("Food", goal: 10)
        BudgetEngine.spend(amount: 5, from: food, note: "x", date: .now, context: context)
        let event = IncomeEvent(totalAmount: 100, date: .now, note: "")
        context.insert(event)
        try context.save()

        for txn in try context.fetch(FetchDescriptor<Transaction>()) {
            context.delete(txn)
        }
        for event in try context.fetch(FetchDescriptor<IncomeEvent>()) {
            context.delete(event)
        }
        for category in try context.fetch(FetchDescriptor<BudgetCategory>()) {
            context.delete(category)
        }

        XCTAssertEqual(try context.fetch(FetchDescriptor<BudgetCategory>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Transaction>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<IncomeEvent>()).count, 0)
    }

    // MARK: - JSONImporter error paths

    func testImportThrowsForMissingFile() {
        let missingURL = FileManager.default.temporaryDirectory.appendingPathComponent("does-not-exist-\(UUID()).json")
        XCTAssertThrowsError(try JSONImporter.importData(from: missingURL, mode: .merge, context: context))
    }

    func testImportThrowsForInvalidJSON() throws {
        let badURL = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID()).json")
        try "not valid json".data(using: .utf8)!.write(to: badURL)
        defer { try? FileManager.default.removeItem(at: badURL) }

        XCTAssertThrowsError(try JSONImporter.importData(from: badURL, mode: .merge, context: context))
    }

    func testDecodeThrowsForMissingRequiredFields() throws {
        let incompleteURL = FileManager.default.temporaryDirectory.appendingPathComponent("incomplete-\(UUID()).json")
        let incompleteJSON = #"{"categories": []}"#
        try incompleteJSON.data(using: .utf8)!.write(to: incompleteURL)
        defer { try? FileManager.default.removeItem(at: incompleteURL) }

        XCTAssertThrowsError(try JSONImporter.decode(from: incompleteURL))
    }

    // MARK: - BudgetEngine.undoIncomeEvent

    func testUndoIncomeEventReversesEveryTransactionAndDeletesTheEvent() throws {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        let event = BudgetEngine.distribute(income: 1200, across: [rent, savings], date: .now, note: "Paycheck", context: context)
        XCTAssertEqual(rent.currentBalance, 1000, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 200, accuracy: 0.001)

        BudgetEngine.undoIncomeEvent(event, context: context)

        XCTAssertEqual(rent.currentBalance, 0, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 0, accuracy: 0.001)

        let events = try context.fetch(FetchDescriptor<IncomeEvent>())
        XCTAssertTrue(events.isEmpty)
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertTrue(allTransactions.isEmpty)
    }

    func testUndoIncomeEventOnlyAffectsItsOwnTransactions() throws {
        let food = makeCategory("Food", goal: 100, required: true)
        let event1 = BudgetEngine.distribute(income: 100, across: [food], date: .now, note: "First", context: context)
        BudgetEngine.spend(amount: 10, from: food, note: "Snack", date: .now, context: context)

        BudgetEngine.undoIncomeEvent(event1, context: context)

        // The manual spend (unrelated to event1) should still be there.
        XCTAssertEqual(food.currentBalance, -10, accuracy: 0.001)
        XCTAssertEqual(food.transactions.count, 1)
    }

    // MARK: - RecurringExpenseEngine.nextDate

    func testNextDateAdvancesByFrequency() {
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))!

        let weekly = RecurringExpenseEngine.nextDate(after: start, frequency: .weekly)
        XCTAssertEqual(calendar.dateComponents([.day], from: start, to: weekly).day, 7)

        let biweekly = RecurringExpenseEngine.nextDate(after: start, frequency: .biweekly)
        XCTAssertEqual(calendar.dateComponents([.day], from: start, to: biweekly).day, 14)

        let monthly = RecurringExpenseEngine.nextDate(after: start, frequency: .monthly)
        XCTAssertEqual(calendar.dateComponents([.month], from: start, to: monthly).month, 1)
    }

    // MARK: - RecurringExpenseEngine.processDueExpenses

    func testProcessDueExpensesSpendsWhenDueDateHasPassed() {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        rent.currentBalance = 1000
        let pastDate = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: pastDate)
        context.insert(expense)

        RecurringExpenseEngine.processDueExpenses(context: context)

        XCTAssertEqual(rent.currentBalance, 0, accuracy: 0.001)
        XCTAssertTrue(expense.nextDueDate > pastDate, "Due date should have advanced")
    }

    func testProcessDueExpensesDoesNothingWhenNotYetDue() {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        rent.currentBalance = 1000
        let futureDate = Calendar.current.date(byAdding: .day, value: 5, to: .now)!
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: futureDate)
        context.insert(expense)

        RecurringExpenseEngine.processDueExpenses(context: context)

        XCTAssertEqual(rent.currentBalance, 1000, accuracy: 0.001, "Nothing should be spent before the due date")
        XCTAssertEqual(expense.nextDueDate, futureDate)
    }

    func testProcessDueExpensesSkipsInactiveExpenses() {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        rent.currentBalance = 1000
        let pastDate = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: pastDate, isActive: false)
        context.insert(expense)

        RecurringExpenseEngine.processDueExpenses(context: context)

        XCTAssertEqual(rent.currentBalance, 1000, accuracy: 0.001, "Inactive expenses shouldn't be processed")
    }

    func testProcessDueExpensesCatchesUpMultipleMissedOccurrences() {
        let gym = makeCategory("Gym", goal: 30, required: false)
        // 4 occurrences are due by "now": the original due date 3 months back,
        // plus one each month since, including today (nextDueDate <= now is
        // inclusive, so landing exactly on "now" after 3 monthly steps still
        // counts as a 4th due payment, not just 3).
        gym.currentBalance = 120
        let calendar = Calendar.current
        // A fixed, deterministic date (not .now) so this test can't flake
        // depending on which day of the month it happens to run on.
        let fixedNow = calendar.date(from: DateComponents(year: 2026, month: 4, day: 15))!
        let firstDue = calendar.date(byAdding: .month, value: -3, to: fixedNow)!
        let expense = RecurringExpense(name: "Gym", amount: 30, category: gym, frequency: .monthly, nextDueDate: firstDue)
        context.insert(expense)

        RecurringExpenseEngine.processDueExpenses(context: context, now: fixedNow)

        XCTAssertEqual(gym.currentBalance, 0, accuracy: 0.001, "Should have caught up all 4 occurrences due by now")
        XCTAssertTrue(expense.nextDueDate > fixedNow)
    }

    // MARK: - Savings cut

    func testSavingsCutTakesPercentageAfterRequiredIsFunded() {
        let rent = makeCategory("Rent", goal: 500, required: true)
        let books = makeCategory("Books", goal: 100, required: false)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        // Income 1000: Rent takes 500, leaving 500. A 20% cut takes 100,
        // leaving 400 for Optional (Books needs only 100, remainder to savings).
        BudgetEngine.distribute(income: 1000, across: [rent, books, savings], date: .now, note: "", savingsCutPercent: 20, context: context)

        XCTAssertEqual(rent.currentBalance, 500, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 100 + 300, accuracy: 0.001, "100 from the cut, plus 300 leftover after Books is funded")
        XCTAssertEqual(books.currentBalance, 100, accuracy: 0.001)
    }

    func testSavingsCutOfZeroChangesNothing() {
        let rent = makeCategory("Rent", goal: 500, required: true)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)

        BudgetEngine.distribute(income: 1000, across: [rent, savings], date: .now, note: "", savingsCutPercent: 0, context: context)

        XCTAssertEqual(rent.currentBalance, 500, accuracy: 0.001)
        XCTAssertEqual(savings.currentBalance, 500, accuracy: 0.001)
    }

    // MARK: - Net Savings can't be deleted

    func testReallocateAndDeleteRefusesToDeleteNetSavings() throws {
        let savings = makeCategory("Savings", goal: 0, isSavings: true)
        savings.currentBalance = 200

        BudgetEngine.reallocateAndDelete(category: savings, allocations: [], allCategories: [savings], context: context)

        let remaining = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertEqual(remaining.count, 1, "Net Savings should still exist")
        XCTAssertEqual(remaining.first!.currentBalance, 200, accuracy: 0.001, "Its balance shouldn't be touched either")
    }

    // MARK: - Age of Money

    func testAgeOfMoneyReturnsNilWithNoSpendingHistory() {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = 500
        XCTAssertNil(BudgetEngine.ageOfMoneyDays(categories: [food], context: context))
    }

    func testAgeOfMoneyEstimatesFromRecentSpending() {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = 300
        // $10/day average spend over the last 30 days (300 total), with $300 on hand -> ~30 days.
        BudgetEngine.spend(amount: 300, from: food, note: "groceries", date: .now, context: context)
        food.currentBalance = 300 // restore balance to simulate money still on hand elsewhere

        let age = BudgetEngine.ageOfMoneyDays(categories: [food], context: context)
        XCTAssertNotNil(age)
        XCTAssertEqual(age!, 30, accuracy: 1)
    }

    func testAgeOfMoneyIgnoresSpendingOlderThan30Days() {
        let food = makeCategory("Food", goal: 0)
        let oldTxn = Transaction(amount: -100, note: "old", date: Calendar.current.date(byAdding: .day, value: -45, to: .now)!, category: food)
        context.insert(oldTxn)
        food.currentBalance = 500

        XCTAssertNil(BudgetEngine.ageOfMoneyDays(categories: [food], context: context), "Spending older than 30 days shouldn't count")
    }

    // MARK: - Overspending summary

    func testOverspendingSummaryReturnsNilWhenNothingIsNegative() {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = 50
        XCTAssertNil(BudgetEngine.overspendingSummary(categories: [food]))
    }

    func testOverspendingSummarySumsNegativeCategoriesExcludingSavings() {
        let food = makeCategory("Food", goal: 0)
        food.currentBalance = -20
        let gas = makeCategory("Gas", goal: 0)
        gas.currentBalance = -30
        let savings = makeCategory("Savings", goal: 0, isSavings: true)
        savings.currentBalance = -100 // shouldn't count even if somehow negative

        let summary = BudgetEngine.overspendingSummary(categories: [food, gas, savings])
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary!.totalOverspent, 50, accuracy: 0.001)
        XCTAssertEqual(summary!.categoryCount, 2)
    }

    // MARK: - CategorySorter

    func testCategorySorterRequiredFirstKeepsRequiredAheadOfOptional() {
        let food = makeCategory("Food", goal: 0, required: false)
        let rent = makeCategory("Rent", goal: 0, required: true)
        let gas = makeCategory("Gas", goal: 0, required: false)

        let sorted = CategorySorter.sort([food, rent, gas], by: .requiredFirst)
        XCTAssertEqual(sorted.first?.name, "Rent")
    }

    func testCategorySorterName() {
        let zoo = makeCategory("Zoo Fund", goal: 0)
        let air = makeCategory("Air Fund", goal: 0)
        let sorted = CategorySorter.sort([zoo, air], by: .name)
        XCTAssertEqual(sorted.map(\.name), ["Air Fund", "Zoo Fund"])
    }

    func testCategorySorterBalanceHighToLow() {
        let a = makeCategory("A", goal: 0)
        a.currentBalance = 10
        let b = makeCategory("B", goal: 0)
        b.currentBalance = 100
        let sorted = CategorySorter.sort([a, b], by: .balanceHighLow)
        XCTAssertEqual(sorted.map(\.name), ["B", "A"])
    }

    // MARK: - Recurring expenses in export/import

    func testExportIncludesRecurringExpenses() throws {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: .now)
        context.insert(expense)
        try context.save()

        _ = try JSONExporter.export(context: context)
        let export = try JSONImporter.decode(from: JSONExporter.exportFileURL())

        XCTAssertEqual(export.recurringExpenses.count, 1)
        XCTAssertEqual(export.recurringExpenses.first?.name, "Rent")
        XCTAssertEqual(export.recurringExpenses.first?.categoryID, rent.id)
    }

    func testReplaceImportRecreatesRecurringExpensesLinkedToTheirCategory() throws {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: .now)
        context.insert(expense)
        try context.save()

        _ = try JSONExporter.export(context: context)
        let result = try JSONImporter.importData(from: JSONExporter.exportFileURL(), mode: .replaceAll, context: context)

        XCTAssertEqual(result.recurringExpensesAdded, 1)
        let restored = try context.fetch(FetchDescriptor<RecurringExpense>())
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.category?.name, "Rent", "The recreated expense should still point at its category, not come back orphaned")
    }

    func testMergeImportSkipsDuplicateRecurringExpensesById() throws {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: .now)
        context.insert(expense)
        try context.save()

        _ = try JSONExporter.export(context: context)
        let result = try JSONImporter.importData(from: JSONExporter.exportFileURL(), mode: .merge, context: context)

        XCTAssertEqual(result.recurringExpensesAdded, 0)
        XCTAssertEqual(result.recurringExpensesSkippedAsDuplicate, 1)
        let all = try context.fetch(FetchDescriptor<RecurringExpense>())
        XCTAssertEqual(all.count, 1, "Shouldn't have been duplicated")
    }

    // MARK: - Paycheck and transfer links surviving export/import

    func testReplaceImportPreservesPaycheckLinkOnTransactions() throws {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        let savings = makeCategory("Savings", goal: 0, isSavings: true)
        BudgetEngine.distribute(income: 1200, across: [rent, savings], date: .now, note: "Paycheck", context: context)
        try context.save()

        _ = try JSONExporter.export(context: context)
        _ = try JSONImporter.importData(from: JSONExporter.exportFileURL(), mode: .replaceAll, context: context)

        let restoredEvents = try context.fetch(FetchDescriptor<IncomeEvent>())
        XCTAssertEqual(restoredEvents.count, 1)
        XCTAssertEqual(restoredEvents.first?.transactions.count, 2, "Both transactions this paycheck created should still point back to it after a restore")
    }

    func testReplaceImportPreservesUndoBehaviorOnARestoredPaycheck() throws {
        // The concrete failure mode this guards against: before this was
        // fixed, a restored IncomeEvent's `transactions` came back empty, so
        // "undo this paycheck" silently did nothing instead of reversing it.
        let rent = makeCategory("Rent", goal: 1000, required: true)
        BudgetEngine.distribute(income: 1000, across: [rent], date: .now, note: "Paycheck", context: context)
        try context.save()

        _ = try JSONExporter.export(context: context)
        _ = try JSONImporter.importData(from: JSONExporter.exportFileURL(), mode: .replaceAll, context: context)

        let restoredEvent = try context.fetch(FetchDescriptor<IncomeEvent>()).first!
        let restoredRent = try context.fetch(FetchDescriptor<BudgetCategory>()).first { $0.name == "Rent" }!
        XCTAssertEqual(restoredRent.currentBalance, 1000, accuracy: 0.001)

        BudgetEngine.undoIncomeEvent(restoredEvent, context: context)

        XCTAssertEqual(restoredRent.currentBalance, 0, accuracy: 0.001, "Undoing a restored paycheck should actually reverse its balance change")
    }

    func testReplaceImportPreservesTransferPairLinkAndBehavior() throws {
        let food = makeCategory("Food", goal: 0)
        let car = makeCategory("Car Fund", goal: 0)
        food.currentBalance = 100
        BudgetEngine.transfer(amount: 30, from: food, to: car, date: .now, note: "", context: context)
        try context.save()

        _ = try JSONExporter.export(context: context)
        _ = try JSONImporter.importData(from: JSONExporter.exportFileURL(), mode: .replaceAll, context: context)

        let restoredTransactions = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertEqual(restoredTransactions.count, 2)
        let pairIDs = Set(restoredTransactions.compactMap(\.transferPairID))
        XCTAssertEqual(pairIDs.count, 1, "Both legs should share the same restored transferPairID")

        // Confirm the link is still functionally alive after a restore, not
        // just present as inert data: deleting one leg should still reverse both.
        let restoredFoodLeg = restoredTransactions.first { $0.amount < 0 }!
        BudgetEngine.deleteTransferPair(restoredFoodLeg, context: context)

        let restoredCategories = try context.fetch(FetchDescriptor<BudgetCategory>())
        XCTAssertEqual(restoredCategories.first { $0.name == "Food" }!.currentBalance, 100, accuracy: 0.001)
        XCTAssertEqual(restoredCategories.first { $0.name == "Car Fund" }!.currentBalance, 0, accuracy: 0.001)
    }

    func testMergeImportOfSameFileTwiceDoesNotDuplicateOrBreakExistingLink() throws {
        let rent = makeCategory("Rent", goal: 1000, required: true)
        BudgetEngine.distribute(income: 1000, across: [rent], date: .now, note: "Paycheck", context: context)
        try context.save()
        _ = try JSONExporter.export(context: context)
        let url = JSONExporter.exportFileURL()

        // Re-importing the same backup in merge mode should be a no-op —
        // everything's already here — and shouldn't disturb the existing link.
        let result = try JSONImporter.importData(from: url, mode: .merge, context: context)

        XCTAssertEqual(result.incomeEventsSkippedAsDuplicate, 1)
        XCTAssertEqual(result.transactionsSkippedAsDuplicate, 1)

        let events = try context.fetch(FetchDescriptor<IncomeEvent>())
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.transactions.count, 1, "The original link shouldn't be touched by a duplicate merge")
    }

    // MARK: - Backward compatibility with backups made before these fields existed

    func testDecodeToleratesBackupFromBeforeRecurringExpensesExisted() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-format-\(UUID()).json")
        let json = """
        {"exportedAt": "2026-01-01T00:00:00Z", "categories": [], "incomeEvents": []}
        """
        try json.data(using: .utf8)!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let export = try JSONImporter.decode(from: url)
        XCTAssertEqual(export.recurringExpenses.count, 0, "A missing key should decode as empty, not throw")
    }

    func testDecodeToleratesTransactionsFromBeforeLinkFieldsExisted() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-txn-format-\(UUID()).json")
        let json = """
        {
          "exportedAt": "2026-01-01T00:00:00Z",
          "categories": [{
            "id": "\(UUID().uuidString)", "name": "Food", "currentBalance": -20, "goalAmount": 0,
            "isRequired": false, "isNetSavings": false, "sortOrder": 0, "createdDate": "2026-01-01T00:00:00Z",
            "transactions": [{"id": "\(UUID().uuidString)", "amount": -20, "note": "Lunch", "date": "2026-01-01T00:00:00Z"}]
          }],
          "incomeEvents": []
        }
        """
        try json.data(using: .utf8)!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let export = try JSONImporter.decode(from: url)
        XCTAssertNil(export.categories.first?.transactions.first?.incomeEventID)
        XCTAssertNil(export.categories.first?.transactions.first?.transferPairID)
    }

    // MARK: - RecurringExpenseEngine — batched save still produces one transaction per occurrence

    func testProcessDueExpensesCreatesOneTransactionPerCaughtUpOccurrence() throws {
        // Guards the batching refactor: saving once at the end (instead of
        // once per occurrence) should still leave one distinct Transaction
        // per missed occurrence, not merge or drop any.
        let gym = makeCategory("Gym", goal: 30, required: false)
        gym.currentBalance = 120
        let calendar = Calendar.current
        let fixedNow = calendar.date(from: DateComponents(year: 2026, month: 4, day: 15))!
        let firstDue = calendar.date(byAdding: .month, value: -3, to: fixedNow)!
        let expense = RecurringExpense(name: "Gym", amount: 30, category: gym, frequency: .monthly, nextDueDate: firstDue)
        context.insert(expense)

        RecurringExpenseEngine.processDueExpenses(context: context, now: fixedNow)

        XCTAssertEqual(gym.transactions.count, 4, "4 missed occurrences should still produce 4 separate transactions")
        XCTAssertTrue(gym.transactions.allSatisfy { $0.amount == -30 && $0.note == "Gym" })
    }

    func testProcessDueExpensesWithNothingDueDoesNotTouchTheStore() throws {
        // The batched save should only fire when something was actually
        // processed — confirm a no-op pass doesn't insert anything.
        let rent = makeCategory("Rent", goal: 1000, required: true)
        rent.currentBalance = 1000
        let futureDate = Calendar.current.date(byAdding: .day, value: 5, to: .now)!
        let expense = RecurringExpense(name: "Rent", amount: 1000, category: rent, frequency: .monthly, nextDueDate: futureDate)
        context.insert(expense)
        try context.save()

        RecurringExpenseEngine.processDueExpenses(context: context)

        XCTAssertEqual(rent.transactions.count, 0)
    }
}
