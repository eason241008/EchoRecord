import XCTest

@testable import EchoRecordMobile

@MainActor
private final class TestRemote: LedgerRemote {
    let address = "http://ledger.local:8787"
    var ledger = UUID().uuidString
    var uploads = [String]()
    var loseReply = false
    var expire = false
    var afterUpload: (() throws -> Void)?
    var records = [LedgerTransaction]()
    func login(pin: String) async throws {}
    func info() async throws -> String {
        if expire { throw LedgerClientError.sessionExpired }
        return ledger
    }
    func upload(_ entry: ManualEntry, ledgerID: String) async throws {
        XCTAssertEqual(ledgerID, ledger)
        uploads.append(entry.id)
        if !records.contains(where: { $0.id == entry.id }) {
            records.append(entry.transaction(categories: []))
        }
        try afterUpload?()
        if loseReply { throw URLError(.networkConnectionLost) }
    }
    func snapshot() async throws -> MobileSnapshot {
        MobileSnapshot(categories: [], confirmed: records, pending: [])
    }
    func confirm(id: String, merchant: String, categoryID: Int64?) async throws {}
    func ignore(id: String) async throws {}
    func logout() async {}
}

final class MobileStoreTests: XCTestCase {
    func testLedgerDayAndAmount() throws {
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-31T13:01:00Z"))
        XCTAssertEqual(LedgerClock.day(midnight), "2027-01-01")
        XCTAssertEqual(LedgerClock.amount(" 12.30 "), 1230)
        XCTAssertEqual(LedgerClock.amount("0.01"), 1)
        XCTAssertEqual(LedgerClock.amount("12,5"), 1250)
        for input in ["0", "-1", "0.001", "1e2", "1,234.50", "1000000000", "NaN", "."] {
            XCTAssertNil(LedgerClock.amount(input), input)
        }
    }

    @MainActor
    func testLostReplyIsRetriedAfterRestartOnlyOnOriginalLedger() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let server = TestRemote()
        let first = MobileStore(file: url, makeRemote: { _ in server })
        try first.add(merchant: " Café ", amountMinor: 1234, date: Date(), categoryID: nil, note: "午餐")
        let id = try XCTUnwrap(first.confirmed.first?.id)
        server.loseReply = true
        let connected = await first.connect(address: server.address, pin: "654321")
        XCTAssertFalse(connected)
        XCTAssertEqual(first.queuedIDs, [id])
        let restored = MobileStore(file: url, makeRemote: { _ in server })
        XCTAssertEqual(restored.confirmed.first?.merchantNormalized, "Café")
        XCTAssertEqual(restored.confirmed.first?.note, "午餐")
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("654321"))
        let original = server.ledger
        server.ledger = UUID().uuidString
        server.loseReply = false
        let other = await restored.connect(address: server.address, pin: "654321")
        XCTAssertFalse(other)
        XCTAssertEqual(server.uploads, [id])
        await restored.disconnect()
        XCTAssertEqual(restored.queuedIDs, [id])
        server.ledger = original
        let success = await restored.connect(address: server.address, pin: "654321")
        XCTAssertTrue(success)
        XCTAssertEqual(server.uploads, [id, id])
        XCTAssertTrue(restored.queuedIDs.isEmpty)
        let offline = MobileStore(file: url)
        XCTAssertEqual(offline.confirmed.map(\.id), [id])
        XCTAssertNotNil(offline.lastSync)
        server.expire = true
        await restored.sync()
        XCTAssertFalse(restored.isConnected)
        XCTAssertEqual(restored.confirmed.count, 1)
        await restored.disconnect()
        XCTAssertTrue(MobileStore(file: url).confirmed.isEmpty)
    }

    @MainActor
    func testAddingWhileSyncingDoesNotLoseChanges() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let server = TestRemote()
        let store = MobileStore(file: url, makeRemote: { _ in server })
        try store.add(merchant: "A", amountMinor: 1, date: Date(), categoryID: nil, note: nil)
        server.afterUpload = {
            server.afterUpload = nil
            try store.add(merchant: "B", amountMinor: 2, date: Date(), categoryID: nil, note: nil)
        }
        _ = await store.connect(address: server.address, pin: "123456")
        XCTAssertEqual(Set(MobileStore(file: url).confirmed.map(\.merchantNormalized)), ["A", "B"])
        await store.sync()
        XCTAssertEqual(Set(server.uploads).count, 2)
        XCTAssertTrue(store.queuedIDs.isEmpty)
    }

    @MainActor
    func testInvalidEntryAndDamagedCacheNeverOverwritten() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MobileStore(file: url)
        XCTAssertThrowsError(try store.add(merchant: " ", amountMinor: 55, date: Date(), categoryID: nil, note: nil))
        XCTAssertThrowsError(try store.add(merchant: "Tea", amountMinor: 0, date: Date(), categoryID: nil, note: nil))
        try store.add(merchant: "Tea", amountMinor: 55, date: Date(), categoryID: nil, note: nil)
        try store.discardQueued(id: XCTUnwrap(store.queuedIDs.first))
        XCTAssertTrue(MobileStore(file: url).confirmed.isEmpty)
        let badData = Data("incomplete".utf8)
        try badData.write(to: url)
        let damaged = MobileStore(file: url)
        XCTAssertNotNil(damaged.errorMessage)
        XCTAssertThrowsError(
            try damaged.add(merchant: "Tea", amountMinor: 55, date: Date(), categoryID: nil, note: nil))
        await damaged.disconnect()
        XCTAssertEqual(try Data(contentsOf: url), badData)
    }
}
