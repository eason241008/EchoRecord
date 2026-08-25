import Darwin
import Foundation
import XCTest
@testable import MacSMSLedger

final class WebAPIIntegrationTests: XCTestCase {
    private struct HTTPResult {
        let response: HTTPURLResponse
        let data: Data
    }

    private enum TestFailure: Error {
        case invalidResponse
        case serverDidNotStart(WebServerState)
        case socketSetup
    }

    private typealias TestBody = @Sendable (
        URL,
        LedgerStore,
        AuthenticationService,
        WebServerController
    ) async throws -> Void

    private func withTestServer(_ body: TestBody) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keychain = KeychainStore(service: "com.local.MacSMSLedger.tests.\(UUID().uuidString)")
        do {
            try await runTestServer(directory: directory, keychain: keychain, body)
        } catch {
            try? keychain.removeAll()
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        try? keychain.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Keep the store and server in a nested lifetime so SQLite has closed its WAL
    /// handles before the outer helper removes the temporary directory.
    private func runTestServer(
        directory: URL,
        keychain: KeychainStore,
        _ body: TestBody
    ) async throws {
        let store = try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"))
        let authentication = try AuthenticationService(keychain: keychain)
        let server = WebServerController(store: store, authentication: authentication)
        let (socket, port) = try Self.makeListeningSocket()
        close(socket)
        let state = await server.start(host: "127.0.0.1", port: port)
        guard case .running = state else {
            throw TestFailure.serverDidNotStart(state)
        }
        do {
            try await body(URL(string: "http://127.0.0.1:\(port)")!, store, authentication, server)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    private func login(baseURL: URL, authentication: AuthenticationService) async throws -> String {
        let pin = try await authentication.currentPIN()
        let result = try await Self.request(
            baseURL: baseURL,
            path: "/api/login",
            method: "POST",
            json: ["pin": pin]
        )
        XCTAssertEqual(result.response.statusCode, 200)
        let setCookie = try XCTUnwrap(result.response.value(forHTTPHeaderField: "Set-Cookie"))
        return String(setCookie.split(separator: ";", maxSplits: 1)[0])
    }

    func testAuthenticationAndSecurityHeaders() async throws {
        try await withTestServer { baseURL, _, authentication, _ in
            let denied = try await Self.request(baseURL: baseURL, path: "/api/dashboard")
            XCTAssertEqual(denied.response.statusCode, 401)
            XCTAssertEqual(denied.response.value(forHTTPHeaderField: "Cache-Control"), "no-store")
            XCTAssertEqual(denied.response.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
            XCTAssertEqual(denied.response.value(forHTTPHeaderField: "Referrer-Policy"), "no-referrer")
            XCTAssertEqual(denied.response.value(forHTTPHeaderField: "X-Frame-Options"), "DENY")
            XCTAssertTrue(denied.response.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("frame-ancestors 'none'") == true)

            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let allowed = try await Self.request(baseURL: baseURL, path: "/api/dashboard", cookie: cookie)
            XCTAssertEqual(allowed.response.statusCode, 200)
            let missing = try await Self.request(baseURL: baseURL, path: "/api/does-not-exist", cookie: cookie)
            XCTAssertEqual(missing.response.statusCode, 404)
        }
    }

    func testTransactionsPaginationDatesAndCreationStatuses() async throws {
        try await withTestServer { baseURL, store, authentication, _ in
            for index in 0..<51 {
                _ = try await store.addManual(
                    merchant: "Merchant \(index)",
                    amountMinor: Int64(100 + index),
                    purchasedAt: Date(timeIntervalSince1970: TimeInterval(1_735_689_600 + index)),
                    categoryID: nil,
                    note: nil
                )
            }
            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let first = try await Self.request(baseURL: baseURL, path: "/api/transactions?limit=50", cookie: cookie)
            XCTAssertEqual(first.response.statusCode, 200)
            let page = try Self.decode(TransactionPage.self, from: first.data)
            XCTAssertEqual(page.items.count, 50)
            XCTAssertNotNil(page.nextCursor)
            let badLimit = try await Self.request(baseURL: baseURL, path: "/api/transactions?limit=201", cookie: cookie)
            let badDate = try await Self.request(baseURL: baseURL, path: "/api/transactions?from=2025-02-30", cookie: cookie)
            let reversed = try await Self.request(baseURL: baseURL, path: "/api/transactions?from=2025-02-02&to=2025-02-01", cookie: cookie)
            XCTAssertEqual(badLimit.response.statusCode, 400)
            XCTAssertEqual(badDate.response.statusCode, 400)
            XCTAssertEqual(reversed.response.statusCode, 400)

            let created = try await Self.request(
                baseURL: baseURL,
                path: "/api/transactions/manual",
                method: "POST",
                cookie: cookie,
                json: [
                    "merchant": "Cafe", "amountMinor": 1234,
                    "purchasedDate": "2025-02-01", "categoryID": NSNull(), "note": NSNull()
                ]
            )
            XCTAssertEqual(created.response.statusCode, 201)
            let exactDay = try await Self.request(
                baseURL: baseURL,
                path: "/api/transactions?from=2025-02-01&to=2025-02-01",
                cookie: cookie
            )
            let exactDayPage = try Self.decode(TransactionPage.self, from: exactDay.data)
            XCTAssertEqual(exactDayPage.items.map(\.merchantNormalized), ["Cafe"])
            var ledgerCalendar = Calendar(identifier: .gregorian)
            ledgerCalendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
            XCTAssertEqual(ledgerCalendar.component(.day, from: exactDayPage.items[0].purchasedAt), 1)
        }
    }

    func testBudgetValidationAndDashboardShape() async throws {
        try await withTestServer { baseURL, store, authentication, _ in
            let formatter = ISO8601DateFormatter()
            _ = try await store.addManual(
                merchant: "January", amountMinor: 1_000,
                purchasedAt: try XCTUnwrap(formatter.date(from: "2025-01-10T01:00:00Z")),
                categoryID: nil, note: nil
            )
            _ = try await store.addManual(
                merchant: "February", amountMinor: 2_000,
                purchasedAt: try XCTUnwrap(formatter.date(from: "2025-02-10T01:00:00Z")),
                categoryID: nil, note: nil
            )
            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let invalid = try await Self.request(
                baseURL: baseURL, path: "/api/budgets", method: "PUT", cookie: cookie,
                json: ["monthlyTotalMinor": 0, "categories": []]
            )
            XCTAssertEqual(invalid.response.statusCode, 400)
            let valid = try await Self.request(
                baseURL: baseURL, path: "/api/budgets", method: "PUT", cookie: cookie,
                json: ["monthlyTotalMinor": 250_000, "categories": []]
            )
            XCTAssertEqual(valid.response.statusCode, 200)
            XCTAssertEqual(try Self.decode(BudgetConfiguration.self, from: valid.data).monthlyTotalMinor, 250_000)
            let dashboardResult = try await Self.request(baseURL: baseURL, path: "/api/dashboard?month=2025-02", cookie: cookie)
            let dashboard = try Self.decode(DashboardSummary.self, from: dashboardResult.data)
            XCTAssertEqual(dashboard.totalBudgetMinor, 250_000)
            XCTAssertEqual(dashboard.month, "2025-02")
            XCTAssertEqual(dashboard.confirmedExpenseMinor, 2_000)
            XCTAssertEqual(dashboard.availableMonths, ["2025-02", "2025-01"])
            XCTAssertEqual(dashboard.trend.count, 6)
            let invalidMonth = try await Self.request(baseURL: baseURL, path: "/api/dashboard?month=2025-13", cookie: cookie)
            XCTAssertEqual(invalidMonth.response.statusCode, 400)
        }
    }

    func testBackupAliasRestoreAndSessionRevocation() async throws {
        try await withTestServer { baseURL, store, authentication, _ in
            _ = try await store.addManual(
                merchant: "Unicode 咖啡店", amountMinor: 4567,
                purchasedAt: Date(timeIntervalSince1970: 1_735_689_600),
                categoryID: nil, note: "本地备份"
            )
            let oldPairingToken = await authentication.currentPairingToken()
            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let canonical = try await Self.request(baseURL: baseURL, path: "/api/backup.json", cookie: cookie)
            XCTAssertEqual(canonical.response.statusCode, 200)
            XCTAssertTrue(canonical.response.value(forHTTPHeaderField: "Content-Disposition")?.contains("echorecord-backup.json") == true)
            XCTAssertEqual(try Self.decode(LedgerBackup.self, from: canonical.data).format, LedgerBackup.formatIdentifier)
            let alias = try await Self.request(baseURL: baseURL, path: "/api/export.json", cookie: cookie)
            XCTAssertEqual(alias.response.statusCode, 200)

            let invalid = try await Self.request(
                baseURL: baseURL, path: "/api/backup/restore", method: "POST",
                cookie: cookie, body: Data("{}".utf8)
            )
            XCTAssertEqual(invalid.response.statusCode, 400)

            let restored = try await Self.request(
                baseURL: baseURL, path: "/api/backup/restore", method: "POST",
                cookie: cookie, body: canonical.data
            )
            XCTAssertEqual(restored.response.statusCode, 200)
            XCTAssertTrue(restored.response.value(forHTTPHeaderField: "Set-Cookie")?.contains("Max-Age=0") == true)
            let oldSession = try await Self.request(baseURL: baseURL, path: "/api/dashboard", cookie: cookie)
            XCTAssertEqual(oldSession.response.statusCode, 401)
            let oldPairingLink = try await Self.request(baseURL: baseURL, path: "/pair?t=\(oldPairingToken)")
            XCTAssertEqual(oldPairingLink.response.statusCode, 401)
        }
    }

    func testListenerFailureCanRetrySameAddress() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keychain = KeychainStore(service: "com.local.MacSMSLedger.tests.\(UUID().uuidString)")
        try await exerciseListenerRetry(directory: directory, keychain: keychain)
        try? keychain.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private func exerciseListenerRetry(directory: URL, keychain: KeychainStore) async throws {
        let store = try LedgerStore(databaseURL: directory.appendingPathComponent("ledger.sqlite3"))
        let authentication = try AuthenticationService(keychain: keychain)
        let server = WebServerController(store: store, authentication: authentication)
        let (socket, port) = try Self.makeListeningSocket()
        let failed = await server.start(host: "127.0.0.1", port: port)
        guard case .failed = failed else {
            close(socket)
            return XCTFail("Expected occupied port to fail, got \(failed)")
        }
        close(socket)
        let retried = await server.start(host: "127.0.0.1", port: port)
        guard case .running = retried else { return XCTFail("Expected retry to run, got \(retried)") }
        await server.stop()
        let stopped = await server.state
        XCTAssertEqual(stopped, .stopped)
    }

    private static func request(
        baseURL: URL,
        path: String,
        method: String = "GET",
        cookie: String? = nil,
        json: [String: Any]? = nil,
        body: Data? = nil
    ) async throws -> HTTPResult {
        var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!)
        request.httpMethod = method
        request.timeoutInterval = 10
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        guard let response = response as? HTTPURLResponse else { throw TestFailure.invalidResponse }
        return HTTPResult(response: response, data: data)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private static func makeListeningSocket() throws -> (Int32, Int) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TestFailure.socketSetup }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(descriptor, 1) == 0 else {
            close(descriptor)
            throw TestFailure.socketSetup
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard nameResult == 0 else {
            close(descriptor)
            throw TestFailure.socketSetup
        }
        return (descriptor, Int(UInt16(bigEndian: address.sin_port)))
    }
}
