import Foundation
import XCTest
@testable import MacSMSLedger

final class LedgerEnhancementTests: XCTestCase {
    func testLegacyDatabaseMigratesWithoutLosingData() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite3")
        var legacy: SQLiteConnection? = try SQLiteConnection(url: url)
        try legacy?.execute("""
            CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE imported_messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT, source_guid TEXT NOT NULL UNIQUE,
                source_rowid INTEGER NOT NULL UNIQUE, sender TEXT, body_hash TEXT NOT NULL,
                raw_text TEXT NOT NULL, received_at TEXT NOT NULL,
                parse_status TEXT NOT NULL, error_text TEXT
            );
            CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, color TEXT NOT NULL);
            CREATE TABLE merchant_rules (id INTEGER PRIMARY KEY AUTOINCREMENT, merchant_key TEXT NOT NULL UNIQUE, category_id INTEGER NOT NULL);
            CREATE TABLE transactions (
                id TEXT PRIMARY KEY, source_guid TEXT UNIQUE, state TEXT NOT NULL, kind TEXT NOT NULL,
                card_last4 TEXT, payment_method TEXT, purchased_at TEXT NOT NULL,
                merchant_raw TEXT NOT NULL, merchant_normalized TEXT NOT NULL,
                amount_minor INTEGER NOT NULL, currency TEXT NOT NULL, category_id INTEGER,
                note TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
            );
            INSERT INTO metadata VALUES('last_scanned_rowid', '77');
            INSERT INTO categories(id, name, color) VALUES(99, '自定义', '#000000');
        """)
        legacy = nil

        let store = try LedgerStore(databaseURL: url)
        let migratedCursor = try await store.lastScannedRowID()
        let migratedCategories = try await store.categories()
        XCTAssertEqual(migratedCursor, 77)
        XCTAssertTrue(migratedCategories.contains { $0.id == 99 && $0.name == "自定义" })

        let checker = try SQLiteConnection(url: url, readOnly: true)
        XCTAssertEqual(try checker.userVersion, 4)
        XCTAssertTrue(try checker.columnExists("dedupe_fingerprint", in: "imported_messages"))
        let aliasTable = try checker.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'merchant_aliases'")
        XCTAssertTrue(try aliasTable.step())
        checker.close()
        await store.close()
    }

    func testMobileLedgerIdentityAndReceiptsSurviveRelaunchButNotRestore() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite3")
        let original = try LedgerStore(databaseURL: url)
        let ledgerID = try await original.mobileLedgerID()
        let input = MobileManualRequest(
            ledgerID: ledgerID, id: UUID(), merchant: "书店", amountMinor: 100,
            purchasedDate: "2026-08-13", categoryID: nil, note: nil
        )
        let inserted = try await original.addMobileManual(input)
        XCTAssertTrue(inserted)
        await original.close()

        let reopened = try LedgerStore(databaseURL: url)
        let sameLedgerID = try await reopened.mobileLedgerID()
        XCTAssertEqual(sameLedgerID, ledgerID)
        let duplicate = try await reopened.addMobileManual(input)
        XCTAssertFalse(duplicate)
        let backup = try await reopened.exportBackup()
        XCTAssertFalse(String(decoding: backup, as: UTF8.self).contains(ledgerID.uuidString))
        try await reopened.restoreBackup(from: backup)
        let newID = try await reopened.mobileLedgerID()
        XCTAssertNotEqual(newID, ledgerID)
        let collision = MobileManualRequest(
            ledgerID: newID, id: input.id, merchant: "使用已存在的交易编号", amountMinor: 101,
            purchasedDate: "2026-08-13", categoryID: nil, note: nil
        )
        do {
            _ = try await reopened.addMobileManual(collision)
            XCTFail("恢复后已有的交易不得被覆盖")
        } catch MobileSyncConflict.duplicateID { }
        let transactions = try await reopened.transactions(state: .confirmed)
        XCTAssertEqual(transactions.map(\.amountMinor), [100])
        await reopened.close()
    }

    func testKeysetPaginationAndDateFilteringAreStable() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let dates = [
            date(2026, 1, 1), date(2026, 1, 2), date(2026, 1, 2),
            date(2026, 1, 3), date(2026, 2, 1)
        ]
        for (index, value) in dates.enumerated() {
            _ = try await store.addManual(merchant: "M\(index)", amountMinor: Int64(index + 1) * 100, purchasedAt: value, categoryID: nil, note: nil)
        }

        let first = try await store.paginatedTransactions(state: .confirmed, limit: 2)
        let second = try await store.paginatedTransactions(state: .confirmed, limit: 2, cursor: first.nextCursor)
        let third = try await store.paginatedTransactions(state: .confirmed, limit: 2, cursor: second.nextCursor)
        let all = first.items + second.items + third.items
        XCTAssertEqual(all.count, 5)
        XCTAssertEqual(Set(all.map(\.id)).count, 5)
        XCTAssertNil(third.nextCursor)

        let filtered = try await store.paginatedTransactions(
            state: .confirmed,
            limit: 50,
            from: date(2026, 1, 2),
            before: date(2026, 1, 4)
        )
        XCTAssertEqual(filtered.items.map(\.merchantNormalized).sorted(), ["M1", "M2", "M3"])
        await store.close()
    }

    func testDashboardAndSixMonthTrend() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let availableCategories = try await store.categories()
        let dining = try XCTUnwrap(availableCategories.first { $0.name == "餐饮" })
        _ = try await store.addManual(merchant: "A", amountMinor: 2_500, purchasedAt: date(2026, 8, 2), categoryID: dining.id, note: nil)
        _ = try await store.addManual(merchant: "B", amountMinor: 1_000, purchasedAt: date(2026, 6, 2), categoryID: nil, note: nil)

        let dashboard = try await store.dashboard(for: date(2026, 8, 15))
        XCTAssertEqual(dashboard.confirmedExpenseMinor, 2_500)
        XCTAssertEqual(dashboard.transactionCount, 1)
        XCTAssertEqual(dashboard.byCategory.first?.amountMinor, 2_500)
        XCTAssertEqual(dashboard.availableMonths, ["2026-08", "2026-07", "2026-06"])
        let diningMerchants = try XCTUnwrap(dashboard.byCategory.first { $0.categoryID == dining.id }?.merchants)
        XCTAssertEqual(diningMerchants, [.init(merchant: "A", amountMinor: 2_500, transactionCount: 1)])
        XCTAssertEqual(dashboard.trend.count, 6)
        XCTAssertEqual(dashboard.trend.map(\.month), ["2026-03", "2026-04", "2026-05", "2026-06", "2026-07", "2026-08"])
        XCTAssertEqual(dashboard.trend.first { $0.month == "2026-06" }?.expenseMinor, 1_000)
        XCTAssertEqual(dashboard.trend.first { $0.month == "2026-07" }?.expenseMinor, 0)
        await store.close()
    }

    func testBackupRoundTripIsWholeReplacementAndInvalidatesOldScanRevision() async throws {
        let (source, sourceDirectory) = try makeStore()
        let (destination, destinationDirectory) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceDirectory)
            try? FileManager.default.removeItem(at: destinationDirectory)
        }
        let availableCategories = try await source.categories()
        let dining = try XCTUnwrap(availableCategories.first { $0.name == "餐饮" })
        let checkpoint = try await source.scanCheckpoint()
        let message = bankMessage(rowID: 10, guid: "backup-source")
        _ = try await source.importBatch([message], advancingCursorTo: 10, expectedRevision: checkpoint.revision)
        let pendingItems = try await source.transactions(state: .pending)
        let pending = try XCTUnwrap(pendingItems.first)
        try await source.confirm(
            id: pending.id,
            categoryID: dining.id,
            merchantNormalized: "McDonald's",
            createRule: true,
            rememberMerchant: true
        )
        let backup = try await source.exportBackup(appVersion: "test")

        _ = try await destination.addManual(merchant: "应被替换", amountMinor: 100, purchasedAt: Date(), categoryID: nil, note: nil)
        let stale = try await destination.scanCheckpoint()
        try await destination.restoreBackup(from: backup)

        let restored = try await destination.transactions()
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.merchantNormalized, "McDonald's")
        _ = try await destination.importMessage(bankMessage(rowID: 11, guid: "backup-alias-source"))
        let pendingAfterRestore = try await destination.transactions(state: .pending)
        XCTAssertEqual(pendingAfterRestore.first?.merchantNormalized, "McDonald's")
        let restoredCursor = try await destination.lastScannedRowID()
        XCTAssertEqual(restoredCursor, 10)
        do {
            _ = try await destination.importBatch([], advancingCursorTo: 11, expectedRevision: stale.revision)
            XCTFail("恢复前的 revision 应失效")
        } catch LedgerError.staleDataset { }
        await source.close()
        await destination.close()
    }

    func testInvalidBackupDoesNotChangeExistingLedger() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await store.addManual(merchant: "Keep", amountMinor: 100, purchasedAt: Date(), categoryID: nil, note: nil)
        let invalid = Data("{\"format\":\"wrong\"}".utf8)
        do {
            try await store.restoreBackup(from: invalid)
            XCTFail("无效备份不应恢复")
        } catch { }
        let surviving = try await store.transactions()
        XCTAssertEqual(surviving.map(\.merchantNormalized), ["Keep"])
        await store.close()
    }

    func testDeletingSMSTransactionDeletesImportedRawSource() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await store.importMessage(bankMessage(rowID: 1, guid: "delete-source"))
        let pendingItems = try await store.transactions(state: .pending)
        let transaction = try XCTUnwrap(pendingItems.first)
        try await store.deleteTransaction(id: transaction.id)

        let backupData = try await store.exportBackup()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(LedgerBackup.self, from: backupData)
        XCTAssertTrue(backup.payload.transactions.isEmpty)
        XCTAssertTrue(backup.payload.importedMessages.isEmpty)
        await store.close()
    }

    func testMissingGUIDUsesExactFingerprintButKeepsLegitimateRepeatedText() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receivedAt = date(2026, 8, 13)
        let first = bankMessage(rowID: 1, guid: nil, receivedAt: receivedAt)
        let duplicate = bankMessage(rowID: 2, guid: nil, receivedAt: receivedAt)
        let later = bankMessage(rowID: 3, guid: nil, receivedAt: receivedAt.addingTimeInterval(1))

        let firstResult = try await store.importMessage(first)
        let duplicateResult = try await store.importMessage(duplicate)
        let laterResult = try await store.importMessage(later)
        let pendingCount = try await store.pendingCount()
        XCTAssertTrue(firstResult.wasNew)
        XCTAssertFalse(duplicateResult.wasNew)
        XCTAssertTrue(laterResult.wasNew)
        XCTAssertEqual(pendingCount, 2)
        await store.close()
    }

    func testCSVNeutralizesSpreadsheetFormulas() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await store.addManual(
            merchant: "=SUM(1,1)", amountMinor: 100, purchasedAt: Date(), categoryID: nil, note: "@danger"
        )
        let csv = String(decoding: try await store.exportCSV(), as: UTF8.self)
        XCTAssertTrue(csv.contains("\"'=SUM(1,1)\""))
        XCTAssertTrue(csv.contains("'@danger"))
        await store.close()
    }

    private func makeStore() throws -> (LedgerStore, URL) {
        let directory = temporaryDirectory()
        return (try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3")), directory)
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func bankMessage(rowID: Int64, guid: String?, receivedAt: Date? = nil) -> SourceMessage {
        SourceMessage(
            rowID: rowID,
            guid: guid,
            sender: "95566",
            text: "您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】",
            receivedAt: receivedAt ?? date(2026, 8, 13)
        )
    }
}
