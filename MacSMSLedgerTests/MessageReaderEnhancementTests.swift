import Foundation
import XCTest
@testable import MacSMSLedger

final class MessageReaderEnhancementTests: XCTestCase {
    func testBlankTextFallsBackToAttributedBodyAndPreservesMissingGUID() async throws {
        let fixture = try MessagesDatabaseFixture()
        defer { fixture.remove() }

        let bankMessage = "您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】"
        var attributedBody = Data([0xFF, 0x00])
        attributedBody.append(contentsOf: bankMessage.utf8)
        attributedBody.append(contentsOf: [0x00, 0xFE])
        try fixture.insertMessage(guid: nil, text: " \n\t ", attributedBody: attributedBody)

        let messages = try await MessagesDatabaseReader(databaseURL: fixture.databaseURL).messages(after: 0)

        let message = try XCTUnwrap(messages.first)
        XCTAssertEqual(messages.count, 1)
        XCTAssertNil(message.guid)
        XCTAssertEqual(message.text, bankMessage)
    }

    func testNonBlankTextRemainsPreferredOverAttributedBody() async throws {
        let fixture = try MessagesDatabaseFixture()
        defer { fixture.remove() }

        let attributedText = "您的信用卡5333VISA于2026年08月13日，在Fallback消费AUD1.00元。【中国银行】"
        let plainText = "plain text wins"
        try fixture.insertMessage(
            guid: "guid-1",
            text: plainText,
            attributedBody: Data(attributedText.utf8)
        )

        let messages = try await MessagesDatabaseReader(databaseURL: fixture.databaseURL).messages(after: 0)

        let message = try XCTUnwrap(messages.first)
        XCTAssertEqual(message.guid, "guid-1")
        XCTAssertEqual(message.text, plainText)
    }

    func testBatchImportAdvancesCursorAndRejectsStaleDatasetRevision() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var store: LedgerStore? = try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"))
        let checkpoint = try await XCTUnwrap(store).scanCheckpoint()
        let message = SourceMessage(
            rowID: 7,
            guid: nil,
            sender: "95566",
            text: "您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】",
            receivedAt: Date()
        )

        let result = try await XCTUnwrap(store).importBatch(
            [message],
            advancingCursorTo: message.rowID,
            expectedRevision: checkpoint.revision
        )

        XCTAssertEqual(result.imported, 1)
        XCTAssertEqual(result.recognized, 1)
        XCTAssertEqual(result.lastScannedRowID, message.rowID)
        var committedCheckpoint = try await XCTUnwrap(store).scanCheckpoint()
        XCTAssertEqual(committedCheckpoint.cursor, message.rowID)

        do {
            _ = try await XCTUnwrap(store).importBatch(
                [SourceMessage(
                    rowID: 8,
                    guid: "future-message",
                    sender: "95566",
                    text: message.text,
                    receivedAt: message.receivedAt
                )],
                advancingCursorTo: 8,
                expectedRevision: checkpoint.revision + 1
            )
            XCTFail("A stale dataset revision must reject the complete batch")
        } catch LedgerError.staleDataset {
            // Expected: neither the candidate nor its cursor may be committed.
        }

        committedCheckpoint = try await XCTUnwrap(store).scanCheckpoint()
        let pendingCount = try await XCTUnwrap(store).pendingCount()
        XCTAssertEqual(committedCheckpoint.cursor, message.rowID)
        XCTAssertEqual(pendingCount, 1)
        store = nil
    }
}

private final class MessagesDatabaseFixture {
    let directory: URL
    let databaseURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        databaseURL = directory.appendingPathComponent("chat.db")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try SQLiteConnection(url: databaseURL)
        try database.execute("""
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE message (
                ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB,
                date INTEGER, handle_id INTEGER, is_from_me INTEGER
            );
            INSERT INTO handle(ROWID, id) VALUES(1, '95566');
        """)
    }

    func insertMessage(guid: String?, text: String?, attributedBody: Data?) throws {
        let database = try SQLiteConnection(url: databaseURL)
        let guidValue = Self.sqlString(guid)
        let textValue = Self.sqlString(text)
        let bodyValue = attributedBody.map {
            "X'" + $0.map { String(format: "%02X", $0) }.joined() + "'"
        } ?? "NULL"
        try database.execute("""
            INSERT INTO message(guid, text, attributedBody, date, handle_id, is_from_me)
            VALUES(\(guidValue), \(textValue), \(bodyValue), 0, 1, 0)
        """)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func sqlString(_ value: String?) -> String {
        value.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" } ?? "NULL"
    }
}
