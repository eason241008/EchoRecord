import Foundation
import XCTest
@testable import MacSMSLedger

final class MessagesDatabaseReaderTests: XCTestCase {
    func testReadsOnlyRowsAfterCursorFromSimulatedDatabase() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("chat.db")
        let database = try SQLiteConnection(url: url)
        try database.execute("""
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE message (
                ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB,
                date INTEGER, handle_id INTEGER, is_from_me INTEGER
            );
            INSERT INTO handle(ROWID, id) VALUES(1, '95566');
            INSERT INTO message VALUES(1, 'old', 'old', NULL, 0, 1, 0);
            INSERT INTO message VALUES(2, 'new', '您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】', NULL, 0, 1, 0);
            INSERT INTO message VALUES(3, 'mine', 'sent by me', NULL, 0, 1, 1);
        """)
        let sample = "您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】"
        var blob = Data([0xFF, 0x00])
        blob.append(contentsOf: sample.utf8)
        blob.append(contentsOf: [0x00, 0xFE])
        let blobHex = blob.map { String(format: "%02X", $0) }.joined()
        try database.execute("INSERT INTO message VALUES(4, 'blob', NULL, X'\(blobHex)', 0, 1, 0)")

        let reader = MessagesDatabaseReader(databaseURL: url)
        let messages = try await reader.messages(after: 1)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.first?.guid, "new")
        XCTAssertEqual(messages.first?.sender, "95566")
        XCTAssertEqual(messages.first?.rowID, 2)
        XCTAssertEqual(messages.last?.guid, "blob")
        XCTAssertEqual(messages.last?.text, sample)
    }
}
