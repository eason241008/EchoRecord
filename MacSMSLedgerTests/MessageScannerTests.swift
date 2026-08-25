import Foundation
import XCTest
@testable import MacSMSLedger

final class MessageScannerTests: XCTestCase {
    func testBankSenderVariantsAreAlwaysScanCandidates() {
        let receivedAt = Date(timeIntervalSince1970: 0)
        for sender in ["95566", "+8695566", "+86（955）66", "+86 (955) 66"] {
            let message = SourceMessage(
                rowID: 1,
                guid: "sender-variant",
                sender: sender,
                text: "不含现有正文关键词的银行通知",
                receivedAt: receivedAt
            )
            XCTAssertTrue(MessageScanner.isBankCandidate(message), sender)
        }

        let unrelated = SourceMessage(
            rowID: 2,
            guid: "unrelated",
            sender: "+86 95567",
            text: "普通短信",
            receivedAt: receivedAt
        )
        XCTAssertFalse(MessageScanner.isBankCandidate(unrelated))
    }

    func testScannerStoresOnlyBankCandidatesAndAdvancesCursor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let messagesURL = directory.appendingPathComponent("chat.db")
        let messages = try SQLiteConnection(url: messagesURL)
        try messages.execute("""
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE message (
                ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB,
                date INTEGER, handle_id INTEGER, is_from_me INTEGER
            );
            INSERT INTO handle VALUES(1, '95566');
            INSERT INTO handle VALUES(2, '+61400000000');
            INSERT INTO message VALUES(1, 'personal', '今晚一起吃饭', NULL, 0, 2, 0);
            INSERT INTO message VALUES(2, 'bank', '您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】', NULL, 0, 1, 0);
        """)

        let store = try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"))
        let scanner = MessageScanner(reader: MessagesDatabaseReader(databaseURL: messagesURL), store: store)
        let outcome = try await scanner.scanOnce()
        let pending = try await store.transactions(state: .pending)
        let cursor = try await store.lastScannedRowID()

        XCTAssertEqual(outcome.scanned, 2)
        XCTAssertEqual(outcome.imported, 1)
        XCTAssertEqual(outcome.recognized, 1)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(cursor, 2)
    }
}
