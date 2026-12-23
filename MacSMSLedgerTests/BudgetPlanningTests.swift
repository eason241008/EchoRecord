import Foundation
import XCTest
@testable import MacSMSLedger

final class BudgetPlanningTests: XCTestCase {
    func testPositiveAndNegativeRolloverContinueFromEnableMonth() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let categories = try await store.categories()
        let category = try XCTUnwrap(categories.first)
        let emptyDashboard = try await store.dashboard(for: date(2026, 8, 1))
        XCTAssertNil(emptyDashboard.totalBudgetMinor)
        try await store.replaceBudgets(
            monthlyTotalMinor: 5_000,
            categoryLimits: [.init(categoryID: category.id, monthlyMinor: 1_000, rolloverEnabled: true)],
            effectiveMonth: date(2026, 8, 1)
        )
        _ = try await store.addManual(
            merchant: "August", amountMinor: 400, purchasedAt: date(2026, 8, 10), categoryID: category.id, note: nil
        )

        let september = try await store.dashboard(for: date(2026, 9, 15))
        let septemberCategory = try XCTUnwrap(september.byCategory.first { $0.categoryID == category.id })
        XCTAssertEqual(septemberCategory.rolloverMinor, 600)
        XCTAssertEqual(septemberCategory.availableMinor, 1_600)

        _ = try await store.addManual(
            merchant: "September", amountMinor: 1_800, purchasedAt: date(2026, 9, 10), categoryID: category.id, note: nil
        )
        let october = try await store.dashboard(for: date(2026, 10, 15))
        XCTAssertEqual(october.byCategory.first { $0.categoryID == category.id }?.rolloverMinor, -200)
        await store.close()
    }

    func testMonthlySnapshotIsImmutableAndGoalProgressIsPlanningOnly() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let categories = try await store.categories()
        let category = try XCTUnwrap(categories.first)
        try await store.replaceBudgets(
            monthlyTotalMinor: 5_000,
            categoryLimits: [.init(
                categoryID: category.id, monthlyMinor: 1_000,
                goalMinor: 5_000, goalMonth: "2026-12"
            )],
            effectiveMonth: date(2026, 8, 1)
        )
        let august = try await store.dashboard(for: date(2026, 8, 15))
        XCTAssertEqual(august.byCategory.first { $0.categoryID == category.id }?.goal?.plannedMinor, 1_000)
        XCTAssertEqual(august.byCategory.first { $0.categoryID == category.id }?.goal?.suggestedMonthlyMinor, 1_000)

        try await store.replaceBudgets(
            monthlyTotalMinor: 9_000,
            categoryLimits: [.init(categoryID: category.id, monthlyMinor: 2_000)],
            effectiveMonth: date(2026, 8, 1)
        )
        let frozenAugust = try await store.dashboard(for: date(2026, 8, 15))
        XCTAssertEqual(frozenAugust.totalBudgetMinor, 5_000)
        XCTAssertEqual(frozenAugust.byCategory.first { $0.categoryID == category.id }?.budgetMinor, 1_000)
        let september = try await store.dashboard(for: date(2026, 9, 15))
        XCTAssertEqual(september.totalBudgetMinor, 9_000)
        XCTAssertEqual(september.byCategory.first { $0.categoryID == category.id }?.budgetMinor, 2_000)
        await store.close()
    }

    func testBudgetInputUsesMonthlyMinorAndAcceptsLegacyField() throws {
        let modern = try JSONEncoder().encode(CategoryBudgetInput(categoryID: 1, monthlyMinor: 500, rolloverEnabled: true))
        let modernJSON = try XCTUnwrap(String(data: modern, encoding: .utf8))
        XCTAssertTrue(modernJSON.contains("\"monthlyMinor\":500"))
        XCTAssertFalse(modernJSON.contains("monthlyLimitMinor"))

        let legacy = Data(#"{"categoryID":1,"monthlyLimitMinor":700}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(CategoryBudgetInput.self, from: legacy).monthlyMinor, 700)
    }

    func testDashboardDoesNotBackfillHistoryOrFreezeFutureTemplate() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let categories = try await store.categories()
        let category = try XCTUnwrap(categories.first)
        try await store.replaceBudgets(
            monthlyTotalMinor: 5_000,
            categoryLimits: [.init(categoryID: category.id, monthlyMinor: 1_000)],
            effectiveMonth: date(2026, 8, 1)
        )

        let historical = try await store.dashboard(for: date(2026, 7, 1))
        XCTAssertNil(historical.totalBudgetMinor)
        XCTAssertTrue(historical.byCategory.isEmpty)

        let firstFuturePreview = try await store.dashboard(for: date(2030, 1, 1))
        XCTAssertEqual(firstFuturePreview.totalBudgetMinor, 5_000)
        try await store.replaceBudgets(
            monthlyTotalMinor: 9_000,
            categoryLimits: [.init(categoryID: category.id, monthlyMinor: 2_000)],
            effectiveMonth: date(2026, 8, 1)
        )
        let updatedFuturePreview = try await store.dashboard(for: date(2030, 1, 1))
        XCTAssertEqual(updatedFuturePreview.totalBudgetMinor, 9_000)
        XCTAssertEqual(updatedFuturePreview.byCategory.first?.budgetMinor, 2_000)
        await store.close()
    }

    private func makeStore() throws -> (LedgerStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // These cases preview future budgets relative to August, independent of the test run date.
        let august = date(2026, 8, 1)
        return (try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"), budgetNow: { august }), directory)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }
}
