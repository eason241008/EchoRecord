import Foundation
import XCTest
@testable import MacSMSLedger

final class LegacyBudgetBackupTests: XCTestCase {
    func testLegacyBudgetsSurviveRestoreAndDashboardWithoutAffectingSpending() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"))
        let categories = try await store.categories()
        let category = try XCTUnwrap(categories.first)
        let empty = try await store.exportBackup()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: empty) as? [String: Any])
        var payload = try XCTUnwrap(object["payload"] as? [String: Any])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for version in [1, 2] {
            var item: [String: Any] = ["categoryID": category.id, "categoryName": category.name]
            if version == 1 {
                item["monthlyLimitMinor"] = 1_000
                payload.removeValue(forKey: "budgetSnapshots")
            } else {
                item["monthlyMinor"] = 1_000
                item["rolloverEnabled"] = true
                item["rolloverStartMonth"] = "2026-08"
                item["goalMinor"] = 5_000
                item["goalStartMonth"] = "2026-08"
                item["goalMonth"] = "2026-12"
                payload["budgetSnapshots"] = [[
                    "month": "2026-08", "monthlyTotalMinor": 4_000,
                    "createdAt": "2026-08-01T00:00:00Z", "categories": [item]
                ]] as [[String: Any]]
            }
            payload["budgets"] = ["monthlyTotalMinor": 5_000, "categories": [item]] as [String: Any]
            object["schemaVersion"] = version
            object["payload"] = payload
            let data = try JSONSerialization.data(withJSONObject: object)
            let expected = try decoder.decode(LedgerBackup.self, from: data).payload
            try await store.restoreBackup(from: data)

            let dashboard = try await store.dashboard()
            XCTAssertTrue(dashboard.byCategory.isEmpty)
            XCTAssertEqual(dashboard.confirmedExpenseMinor, 0)
            let exported = try await store.exportBackup()
            let restored = try decoder.decode(LedgerBackup.self, from: exported).payload
            XCTAssertEqual(restored.budgets, expected.budgets)
            XCTAssertEqual(restored.budgets.categories.first?.monthlyMinor, 1_000)
            XCTAssertEqual(restored.budgetSnapshots, expected.budgetSnapshots ?? [])
        }
        await store.close()
    }
}
