import Foundation
import XCTest

@testable import EchoRecordMobile

final class LedgerClientTests: XCTestCase {
    @MainActor
    func testOnlyMacLedgerAddressesAccepted() async throws {
        for host in ["172.20.10.2", "192.168.1.101", "10.10.0.2", "172.31.1.2", "eason-mac.local"] {
            for input in [host, host + ":8787", "  http://" + host + ":8787/\n"] {
                XCTAssertEqual(try LedgerClient(address: input).address, "http://" + host + ":8787")
            }
        }
        for input in [
            "", "172.32.1.2", "172.15.1.2", "192.168.1.256", "10.2", "010.0.0.1",
            "https://mac.local", "mac.local:80", "example.org", "mac.local.example.com",
            "mac.local?x=1", "mac.local#x", "mac.local/api/login", "mac.local/pair?t=1",
            "mac.local@other.local", "user:pin@mac.local", "a..local", ".local", "%61.local",
        ] {
            XCTAssertThrowsError(try LedgerClient(address: input), input)
        }
    }

    #if DEBUG
        @MainActor
        func testReadsEveryPageAndDropsDuplicatesAcrossStates() async throws {
            let client = try LedgerClient(testingPort: 18001, protocolClasses: [LedgerResponseStub.self])
            let snapshot = try await client.snapshot()
            XCTAssertEqual(snapshot.categories.first?.name, "餐饮")
            XCTAssertEqual(snapshot.confirmed.map(\.id), ["1", "2"])
            XCTAssertEqual(snapshot.pending.map(\.id), ["3"])
        }

        @MainActor
        func testMismatchedAcknowledgementAndInvalidPINAreNotSuccess() async throws {
            let client = try LedgerClient(testingPort: 18005, protocolClasses: [LedgerResponseStub.self])
            let entry = ManualEntry(
                id: UUID().uuidString, merchant: "Market", amountMinor: 1250,
                purchasedDate: "2026-02-01", categoryID: nil, note: nil)
            do {
                try await client.upload(entry, ledgerID: UUID().uuidString)
                XCTFail("服务器确认的交易编号与本机记录不符")
            } catch LedgerClientError.failure(let message) { XCTAssertTrue(message.contains("交易编号")) }
            do {
                try await client.login(pin: "12345x")
                XCTFail("PIN 必须为 6 位数字")
            } catch LedgerClientError.failure(let message) { XCTAssertTrue(message.contains("PIN")) }
        }

        @MainActor
        func testRejectsCursorCyclesAndIncompatibleServers() async throws {
            let looping = try LedgerClient(testingPort: 18002, protocolClasses: [LedgerResponseStub.self])
            do {
                _ = try await looping.snapshot()
                XCTFail("重复游标不得覆盖本机缓存")
            } catch LedgerClientError.failure(let message) { XCTAssertTrue(message.contains("分页")) }
            let legacy = try LedgerClient(testingPort: 18003, protocolClasses: [LedgerResponseStub.self])
            do {
                _ = try await legacy.info()
                XCTFail("旧版服务不能接受手机写入")
            } catch LedgerClientError.failure(let message) { XCTAssertTrue(message.contains("更新")) }
            let expired = try LedgerClient(testingPort: 18004, protocolClasses: [LedgerResponseStub.self])
            do {
                _ = try await expired.info()
                XCTFail("会话过期应重新登录")
            } catch LedgerClientError.sessionExpired {}
        }
    #endif
}

#if DEBUG
    private final class LedgerResponseStub: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            let (status, body) = response(for: url)
            let reply = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        private func response(for url: URL) -> (Int, String) {
            if url.port == 18005 { return (201, #"{"id":"00000000-0000-0000-0000-000000000000"}"#) }
            if url.port == 18003 { return (404, "") }
            if url.port == 18004 { return (401, "") }
            if url.path == "/api/categories" { return (200, #"[{"id":1,"name":"餐饮","color":"blue"}]"#) }
            let pending = url.path == "/api/pending"
            let next = url.query?.contains("cursor=next") == true
            let ids = pending ? ["1", "3"] : (next ? ["1", "2"] : ["1"])
            let rows = ids.map { id in
                """
                {"id":"\(id)","merchantRaw":"Cafe","merchantNormalized":"Cafe","state":"\(pending ? "pending" : "confirmed")",
                "kind":"purchase","amountMinor":100,"currency":"AUD","createdAt":"2026-01-01T00:00:00Z",
                "updatedAt":"2026-01-01T00:00:00Z","purchasedAt":"2026-01-01T00:00:00Z"}
                """
            }
            let more = url.port == 18002 || (!pending && !next)
            let cursor = more ? #""next""# : "null"
            return (
                200,
                """
                {"items":[\(rows.joined(separator: ","))],"nextCursor":\(cursor)}
                """
            )
        }
    }
#endif
