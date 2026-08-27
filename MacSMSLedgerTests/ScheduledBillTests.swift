import Foundation
import XCTest
@testable import MacSMSLedger

final class ScheduledBillTests: XCTestCase {
    func testMonthlySuggestionCanBeEditedConfirmedAndMarkedPaid() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        for month in 6...8 {
            _ = try await store.addManual(
                merchant: "OPTUS MOBILE", amountMinor: Int64(3_490 + month),
                purchasedAt: date(2026, month, 2), categoryID: nil, note: nil
            )
        }
        let suggestions = try await store.scheduledBillSuggestions(referenceDate: date(2026, 8, 20))
        let suggestion = try XCTUnwrap(suggestions.first)
        XCTAssertEqual(suggestion.frequency, .monthly)
        XCTAssertEqual(suggestion.expectedAmountMinor, 3_497)
        XCTAssertEqual(suggestion.nextDueDate, "2026-09-02")

        let bill = try await store.confirmScheduledBillSuggestion(
            id: suggestion.id, merchantName: "Optus", expectedAmountMinor: 3_500,
            nextDueDate: "2026-09-02", note: "手机套餐", referenceDate: date(2026, 8, 20)
        )
        XCTAssertEqual(bill.merchantName, "Optus")
        let suggestionsAfterConfirm = try await store.scheduledBillSuggestions(referenceDate: date(2026, 8, 20))
        XCTAssertTrue(suggestionsAfterConfirm.isEmpty)

        let beforePayment = try await store.dashboard(for: date(2026, 9, 1))
        XCTAssertEqual(beforePayment.scheduledRemainingMinor, 3_500)
        _ = try await store.addManual(
            merchant: "OPTUS MOBILE", amountMinor: 250,
            purchasedAt: date(2026, 9, 1), categoryID: nil, note: nil
        )
        let afterUnrelatedPurchase = try await store.dashboard(for: date(2026, 9, 1))
        XCTAssertEqual(afterUnrelatedPurchase.scheduledRemainingMinor, 3_500)
        _ = try await store.addManual(
            merchant: "OPTUS MOBILE", amountMinor: 3_500,
            purchasedAt: date(2026, 9, 2), categoryID: nil, note: nil
        )
        let afterPayment = try await store.dashboard(for: date(2026, 9, 20))
        XCTAssertEqual(afterPayment.scheduledRemainingMinor, 0)
        XCTAssertEqual(afterPayment.scheduledOccurrences.first?.isPaid, true)
        await store.close()
    }

    func testDismissPersistsAndBackupVersionTwoRoundTrips() async throws {
        let (source, sourceDirectory) = try makeStore()
        let (destination, destinationDirectory) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceDirectory)
            try? FileManager.default.removeItem(at: destinationDirectory)
        }
        for month in 6...8 {
            _ = try await source.addManual(
                merchant: "GYM", amountMinor: 2_000,
                purchasedAt: date(2026, month, 5), categoryID: nil, note: nil
            )
        }
        let initialSuggestions = try await source.scheduledBillSuggestions(referenceDate: date(2026, 8, 20))
        let suggestion = try XCTUnwrap(initialSuggestions.first)
        try await source.dismissScheduledBillSuggestion(id: suggestion.id, referenceDate: date(2026, 8, 20))
        let dismissedSuggestions = try await source.scheduledBillSuggestions(referenceDate: date(2026, 8, 20))
        XCTAssertTrue(dismissedSuggestions.isEmpty)
        _ = try await source.createScheduledBill(
            merchantName: "Rent", expectedAmountMinor: 100_000,
            frequency: .monthly, nextDueDate: "2026-09-01"
        )
        let categories = try await source.categories()
        let category = try XCTUnwrap(categories.first)
        try await source.replaceBudgets(
            monthlyTotalMinor: 200_000,
            categoryLimits: [.init(categoryID: category.id, monthlyMinor: 50_000)],
            effectiveMonth: date(2026, 8, 1)
        )

        let data = try await source.exportBackup()
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
        try await destination.restoreBackup(from: data)
        let restoredSuggestions = try await destination.scheduledBillSuggestions(referenceDate: date(2026, 8, 20))
        XCTAssertTrue(restoredSuggestions.isEmpty)
        let restoredBills = try await destination.scheduledBills()
        XCTAssertEqual(restoredBills.first?.merchantName, "Rent")
        let restoredDashboard = try await destination.dashboard(for: date(2026, 8, 15))
        XCTAssertEqual(restoredDashboard.totalBudgetMinor, 200_000)

        var legacy = object
        legacy["schemaVersion"] = 1
        var legacyPayload = try XCTUnwrap(legacy["payload"] as? [String: Any])
        legacyPayload.removeValue(forKey: "budgetSnapshots")
        legacyPayload.removeValue(forKey: "scheduledBills")
        legacyPayload.removeValue(forKey: "dismissedScheduledBillMerchantKeys")
        legacy["payload"] = legacyPayload
        try await destination.restoreBackup(from: JSONSerialization.data(withJSONObject: legacy))
        let legacyBills = try await destination.scheduledBills()
        XCTAssertTrue(legacyBills.isEmpty)

        var future = object
        future["schemaVersion"] = 3
        let futureData = try JSONSerialization.data(withJSONObject: future)
        do {
            try await destination.restoreBackup(from: futureData)
            XCTFail("未来备份版本必须被拒绝")
        } catch LedgerError.unsupportedBackupVersion(3) { }

        var damagedV2 = object
        var damagedPayload = try XCTUnwrap(damagedV2["payload"] as? [String: Any])
        damagedPayload.removeValue(forKey: "scheduledBills")
        damagedV2["payload"] = damagedPayload
        do {
            try await destination.restoreBackup(from: JSONSerialization.data(withJSONObject: damagedV2))
            XCTFail("第 2 版备份缺少新增字段时必须拒绝")
        } catch LedgerError.invalidInput { }
        await source.close()
        await destination.close()
    }

    func testScheduledBillCRUDValidatesSydneyLedgerDates() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await store.createScheduledBill(
                merchantName: "Bad", expectedAmountMinor: 100,
                frequency: .monthly, nextDueDate: "2026-02-30"
            )
            XCTFail("无效日期必须被拒绝")
        } catch LedgerError.invalidInput { }

        let created = try await store.createScheduledBill(
            merchantName: "Rent", expectedAmountMinor: 100_000,
            frequency: .monthly, nextDueDate: "2026-09-01"
        )
        let updated = try await store.updateScheduledBill(
            id: created.id, merchantName: "Rent AU", expectedAmountMinor: 101_000,
            frequency: .monthly, nextDueDate: "2026-10-01", isEnabled: false, note: nil
        )
        XCTAssertEqual(updated.expectedAmountMinor, 101_000)
        XCTAssertFalse(updated.isEnabled)
        try await store.deleteScheduledBill(id: created.id)
        let remainingBills = try await store.scheduledBills()
        XCTAssertTrue(remainingBills.isEmpty)
        await store.close()
    }

    private func makeStore() throws -> (LedgerStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3")), directory)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }
}
