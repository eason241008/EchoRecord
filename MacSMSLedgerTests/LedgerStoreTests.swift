import Foundation
import XCTest
@testable import MacSMSLedger

final class LedgerStoreTests: XCTestCase {
    private var directory: URL!
    private var store: LedgerStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"))
    }

    override func tearDownWithError() throws {
        store = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    func testImportIsIdempotentAndStartsPending() async throws {
        let message = sourceMessage(guid: "message-1", rowID: 10)
        let first = try await store.importMessage(message)
        let second = try await store.importMessage(message)

        XCTAssertEqual(first, ImportResult(wasNew: true, parsed: true))
        XCTAssertEqual(second, ImportResult(wasNew: false, parsed: false))
        let pendingCount = try await store.pendingCount()
        let pendingTransactions = try await store.transactions(state: .pending)
        XCTAssertEqual(pendingCount, 1)
        XCTAssertEqual(pendingTransactions.count, 1)
    }

    func testUnrecognizedMessageNeverCreatesTransaction() async throws {
        let message = SourceMessage(rowID: 11, guid: "message-2", sender: "bank", text: "余额提醒", receivedAt: Date())
        let result = try await store.importMessage(message)
        let pendingCount = try await store.pendingCount()
        XCTAssertEqual(result, ImportResult(wasNew: true, parsed: false))
        XCTAssertEqual(pendingCount, 0)
    }

    func testReprocessesPreviouslyUnrecognizedMessageAfterParserExpansion() async throws {
        let databaseURL = directory.appendingPathComponent("ledger.sqlite3")
        let direct = try SQLiteConnection(url: databaseURL)
        try direct.execute("""
            INSERT INTO imported_messages(
                source_guid, source_rowid, sender, body_hash, dedupe_fingerprint,
                raw_text, received_at, parse_status, error_text
            ) VALUES(
                'legacy-direct-card', 99, '+8695566', 'legacy-hash', NULL,
                '您的信用卡5333于2026年07月22日，在Optus消费AUD35.00元。【中国银行】',
                '2026-07-22T00:00:00.000Z', 'unrecognized', '旧解析器不支持'
            )
        """)
        direct.close()

        let firstRecovery = try await store.reprocessUnrecognizedMessages()
        let secondRecovery = try await store.reprocessUnrecognizedMessages()
        XCTAssertEqual(firstRecovery, 1)
        XCTAssertEqual(secondRecovery, 0)

        let pending = try await store.transactions(state: .pending)
        let recovered = try XCTUnwrap(pending.first)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(recovered.paymentMethod, "信用卡")
        XCTAssertEqual(recovered.merchantRaw, "Optus")
        XCTAssertEqual(recovered.amountMinor, 3_500)
    }

    func testOnlyConfirmedTransactionAppearsInDashboardAndExports() async throws {
        _ = try await store.importMessage(sourceMessage(guid: "message-3", rowID: 12))
        let pendingItems = try await store.transactions(state: .pending)
        let categories = try await store.categories()
        let pending = try XCTUnwrap(pendingItems.first)
        let category = try XCTUnwrap(categories.first { $0.name == "餐饮" })

        let before = try await store.dashboard(for: pending.purchasedAt)
        XCTAssertEqual(before.confirmedExpenseMinor, 0)

        try await store.confirm(id: pending.id, categoryID: category.id, merchantNormalized: "McDona", createRule: true)
        let after = try await store.dashboard(for: pending.purchasedAt)
        XCTAssertEqual(after.confirmedExpenseMinor, 945)
        XCTAssertEqual(after.transactionCount, 1)
        XCTAssertEqual(after.byCategory.first?.category, "餐饮")

        let csv = String(decoding: try await store.exportCSV(), as: UTF8.self)
        XCTAssertTrue(csv.contains("9.45"))
        XCTAssertTrue(csv.contains("McDona"))
        let json = try JSONSerialization.jsonObject(with: try await store.exportJSON()) as? [[String: Any]]
        XCTAssertEqual(json?.count, 1)
    }

    func testCursorPersists() async throws {
        let initial = try await store.lastScannedRowID()
        XCTAssertEqual(initial, 0)
        try await store.setLastScannedRowID(42)
        let updated = try await store.lastScannedRowID()
        XCTAssertEqual(updated, 42)
    }

    func testMerchantRulePreselectsCategoryForLaterMessage() async throws {
        _ = try await store.importMessage(sourceMessage(guid: "rule-1", rowID: 20))
        let firstPending = try await store.transactions(state: .pending)
        let first = try XCTUnwrap(firstPending.first)
        let categories = try await store.categories()
        let dining = try XCTUnwrap(categories.first { $0.name == "餐饮" })
        try await store.confirm(id: first.id, categoryID: dining.id, merchantNormalized: "McDona", createRule: true)

        _ = try await store.importMessage(sourceMessage(guid: "rule-2", rowID: 21))
        let pendingItems = try await store.transactions(state: .pending)
        XCTAssertEqual(pendingItems.count, 1)
        XCTAssertEqual(pendingItems.first?.categoryID, dining.id)
    }

    func testRememberedMerchantNameUpdatesHistoryAndFutureMessages() async throws {
        _ = try await store.importMessage(sourceMessage(guid: "alias-1", rowID: 30))
        _ = try await store.importMessage(sourceMessage(guid: "alias-2", rowID: 31))
        let initial = try await store.transactions(state: .pending)
        let first = try XCTUnwrap(initial.first { $0.sourceGUID == "alias-1" })

        try await store.confirm(
            id: first.id,
            categoryID: nil,
            merchantNormalized: "McDonald's",
            createRule: false,
            rememberMerchant: true
        )

        let existing = try await store.transactions()
        XCTAssertTrue(existing.allSatisfy { $0.merchantNormalized == "McDonald's" })
        _ = try await store.importMessage(sourceMessage(guid: "alias-3", rowID: 32))
        let future = try await store.transactions(state: .pending)
        XCTAssertTrue(future.allSatisfy { $0.merchantNormalized == "McDonald's" })
    }

    private func sourceMessage(guid: String, rowID: Int64) -> SourceMessage {
        SourceMessage(
            rowID: rowID,
            guid: guid,
            sender: "中国银行",
            text: "您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】",
            receivedAt: Date()
        )
    }
}
