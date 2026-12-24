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

    typealias TestBody = @Sendable (
        URL,
        LedgerStore,
        AuthenticationService,
        WebServerController
    ) async throws -> Void

    func withTestServer(_ body: TestBody) async throws {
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
            let entry = try XCTUnwrap(exactDayPage.items.first)
            XCTAssertEqual(ledgerCalendar.component(.day, from: entry.purchasedAt), 1)
            let edit = try await Self.request(
                baseURL: baseURL, path: "/api/transactions/\(entry.id)", method: "PUT", cookie: cookie,
                json: ["merchant": "Cafe 2", "amountMinor": 1500, "purchasedAt": "2025-02-01T01:00:00Z",
                       "rememberMerchant": false]
            )
            XCTAssertEqual(edit.response.statusCode, 200)
            let updated = try await store.transactions(state: .confirmed)
            XCTAssertEqual(updated.first { $0.id == entry.id }?.merchantNormalized, "Cafe 2")
        }
    }

    func testMobileManualUploadsAreAuthenticatedAndIdempotent() async throws {
        try await withTestServer { baseURL, store, authentication, _ in
            let read = try await Self.request(baseURL: baseURL, path: "/api/mobile/info")
            let write = try await Self.request(baseURL: baseURL, path: "/api/mobile/manual", method: "POST")
            XCTAssertEqual(read.response.statusCode, 401)
            XCTAssertEqual(write.response.statusCode, 401)

            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let info = try await Self.request(baseURL: baseURL, path: "/api/mobile/info", cookie: cookie)
            XCTAssertEqual(info.response.statusCode, 200)
            let data = try XCTUnwrap(JSONSerialization.jsonObject(with: info.data) as? [String: Any])
            XCTAssertEqual(data["version"] as? Int, 1)
            let ledgerID = try XCTUnwrap(data["ledgerID"] as? String)
            XCTAssertNotNil(UUID(uuidString: ledgerID))

            let id = UUID().uuidString
            let categories = try await store.categories()
            let category = try XCTUnwrap(categories.first)
            let entry: [String: Any] = [
                "ledgerID": ledgerID, "id": id, "merchant": " Cafe ", "amountMinor": 945,
                "purchasedDate": "2026-10-04", "categoryID": category.id, "note": "离线"
            ]
            func upload(_ changes: [String: Any] = [:]) async throws -> HTTPResult {
                try await Self.request(
                    baseURL: baseURL, path: "/api/mobile/manual", method: "POST", cookie: cookie,
                    json: entry.merging(changes) { _, new in new }
                )
            }

            let wrongLedger = try await upload(["ledgerID": UUID().uuidString])
            XCTAssertEqual(wrongLedger.response.statusCode, 409)
            for invalid in [
                ["id": "bad"], ["amountMinor": 0], ["merchant": " "], ["categoryID": -1],
                ["purchasedDate": "2026-02-30"], ["note": String(repeating: "a", count: 301)]
            ] as [[String: Any]] {
                let failed = try await upload(invalid)
                XCTAssertEqual(failed.response.statusCode, 400)
            }
            let created = try await upload()
            XCTAssertEqual(created.response.statusCode, 201)
            XCTAssertEqual(try Self.decode(CreateResponse.self, from: created.data).id, id)
            let replay = try await upload(["id": id.lowercased()])
            XCTAssertEqual(replay.response.statusCode, 200)
            XCTAssertEqual(try Self.decode(CreateResponse.self, from: replay.data).id, id)
            let conflict = try await upload(["amountMinor": 946])
            XCTAssertEqual(conflict.response.statusCode, 409)
            let confirmed = try await store.transactions(state: .confirmed)
            XCTAssertEqual(confirmed.map(\.id), [id])
            XCTAssertEqual(confirmed.first?.merchantNormalized, "Cafe")
            XCTAssertEqual(confirmed.first?.categoryID, category.id)
            XCTAssertEqual(confirmed.first?.amountMinor, 945)
            XCTAssertEqual(confirmed.first?.note, "离线")
            let day = try await Self.request(
                baseURL: baseURL, path: "/api/transactions?from=2026-10-04&to=2026-10-04", cookie: cookie
            )
            XCTAssertEqual(try Self.decode(TransactionPage.self, from: day.data).items.map(\.id), [id])

            try await store.deleteTransaction(id: id)
            let afterDeletion = try await upload()
            XCTAssertEqual(afterDeletion.response.statusCode, 200)
            let remaining = try await store.transactions(state: .confirmed)
            XCTAssertTrue(remaining.isEmpty)

            let backup = try await store.exportBackup()
            try await store.restoreBackup(from: backup)
            let stale = try await upload(["id": UUID().uuidString])
            XCTAssertEqual(stale.response.statusCode, 409)
        }
    }

    func testDashboardShowsActualSpendingAndBillsWithoutBudgetAPI() async throws {
        try await withTestServer { baseURL, store, authentication, _ in
            let categories = try await store.categories()
            let dining = try XCTUnwrap(categories.first { $0.name == "餐饮" })
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
            let currentMonthStart = try XCTUnwrap(calendar.date(from: calendar.dateComponents([.year, .month], from: Date())))
            let previousMonthStart = try XCTUnwrap(calendar.date(byAdding: .month, value: -1, to: currentMonthStart))
            func monthName(_ date: Date) -> String {
                let components = calendar.dateComponents([.year, .month], from: date)
                return String(format: "%04d-%02d", components.year!, components.month!)
            }
            let currentMonth = monthName(currentMonthStart)
            let previousMonth = monthName(previousMonthStart)
            _ = try await store.addManual(
                merchant: "Previous month", amountMinor: 1_000,
                purchasedAt: try XCTUnwrap(calendar.date(byAdding: .day, value: 9, to: previousMonthStart)),
                categoryID: nil, note: nil
            )
            _ = try await store.addManual(
                merchant: "Current month", amountMinor: 2_000,
                purchasedAt: try XCTUnwrap(calendar.date(byAdding: .day, value: 9, to: currentMonthStart)),
                categoryID: dining.id, note: nil
            )
            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let read = try await Self.request(baseURL: baseURL, path: "/api/budgets", cookie: cookie)
            XCTAssertEqual(read.response.statusCode, 404)
            let write = try await Self.request(
                baseURL: baseURL, path: "/api/budgets", method: "PUT", cookie: cookie,
                json: ["monthlyTotalMinor": 250_000, "categories": []]
            )
            XCTAssertEqual(write.response.statusCode, 404)
            _ = try await store.createScheduledBill(
                merchantName: "Phone plan",
                expectedAmountMinor: 3_500,
                frequency: .monthly,
                nextDueDate: "\(currentMonth)-20"
            )
            let dashboardResult = try await Self.request(baseURL: baseURL, path: "/api/dashboard?month=\(currentMonth)", cookie: cookie)
            let dashboard = try Self.decode(DashboardSummary.self, from: dashboardResult.data)
            let json = String(decoding: dashboardResult.data, as: UTF8.self)
            for field in ["totalBudgetMinor", "remainingMinor", "projectedMonthEndRemainingMinor",
                          "budgetMinor", "rolloverMinor", "availableMinor", "goal"] {
                XCTAssertFalse(json.contains("\"\(field)\""), field)
            }
            XCTAssertEqual(dashboard.month, currentMonth)
            XCTAssertEqual(dashboard.confirmedExpenseMinor, 2_000)
            XCTAssertEqual(dashboard.scheduledRemainingMinor, 3_500)
            XCTAssertEqual(dashboard.scheduledOccurrences.count, 1)
            let diningSummary = try XCTUnwrap(dashboard.byCategory.first { $0.categoryID == dining.id })
            XCTAssertEqual(diningSummary.amountMinor, 2_000)
            XCTAssertEqual(diningSummary.merchants.first?.merchant, "Current month")
            XCTAssertEqual(dashboard.availableMonths, [currentMonth, previousMonth])
            XCTAssertEqual(dashboard.trend.count, 6)
            let invalidMonth = try await Self.request(baseURL: baseURL, path: "/api/dashboard?month=2025-13", cookie: cookie)
            XCTAssertEqual(invalidMonth.response.statusCode, 400)
        }
    }

    func testScheduledBillsAuthenticationValidationCRUDAndSuggestions() async throws {
        try await withTestServer { baseURL, store, authentication, _ in
            let protectedPaths = [
                "/api/scheduled-bills",
                "/api/scheduled-bill-suggestions"
            ]
            for path in protectedPaths {
                let denied = try await Self.request(baseURL: baseURL, path: path)
                XCTAssertEqual(denied.response.statusCode, 401, path)
            }

            let deniedCreate = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills",
                method: "POST",
                json: Self.scheduledBillJSON()
            )
            XCTAssertEqual(deniedCreate.response.statusCode, 401)
            let deniedUpdate = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills/missing",
                method: "PUT",
                json: Self.scheduledBillJSON()
            )
            XCTAssertEqual(deniedUpdate.response.statusCode, 401)
            let deniedDelete = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills/missing",
                method: "DELETE"
            )
            XCTAssertEqual(deniedDelete.response.statusCode, 401)
            for path in [
                "/api/scheduled-bill-suggestions/missing/confirm",
                "/api/scheduled-bill-suggestions/missing/dismiss"
            ] {
                let denied = try await Self.request(baseURL: baseURL, path: path, method: "POST")
                XCTAssertEqual(denied.response.statusCode, 401, path)
            }

            let cookie = try await self.login(baseURL: baseURL, authentication: authentication)
            let invalidDate = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills",
                method: "POST",
                cookie: cookie,
                json: Self.scheduledBillJSON(nextDueDate: "2025-02-30")
            )
            XCTAssertEqual(invalidDate.response.statusCode, 400)
            let invalidCadence = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills",
                method: "POST",
                cookie: cookie,
                json: Self.scheduledBillJSON(frequency: "daily")
            )
            XCTAssertEqual(invalidCadence.response.statusCode, 400)

            let created = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills",
                method: "POST",
                cookie: cookie,
                json: Self.scheduledBillJSON()
            )
            XCTAssertEqual(created.response.statusCode, 201)
            let id = try Self.decode(CreateResponse.self, from: created.data).id

            let listed = try await Self.request(baseURL: baseURL, path: "/api/scheduled-bills", cookie: cookie)
            XCTAssertEqual(listed.response.statusCode, 200)
            let listObject = try XCTUnwrap(JSONSerialization.jsonObject(with: listed.data) as? [[String: Any]])
            XCTAssertEqual(listObject.count, 1)
            XCTAssertEqual(listObject.first?["id"] as? String, id)

            let updated = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills/\(id)",
                method: "PUT",
                cookie: cookie,
                json: Self.scheduledBillJSON(merchantName: "Internet", nextDueDate: "2025-04-15")
            )
            XCTAssertEqual(updated.response.statusCode, 200)
            let missingUpdate = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills/missing",
                method: "PUT",
                cookie: cookie,
                json: Self.scheduledBillJSON()
            )
            XCTAssertEqual(missingUpdate.response.statusCode, 404)

            let suggestions = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions",
                cookie: cookie
            )
            XCTAssertEqual(suggestions.response.statusCode, 200)

            let formatter = ISO8601DateFormatter()
            let recurringMerchants = [
                "Video Subscription": 1_499,
                "Gym Membership": 2_500,
                "Cloud Storage": 999
            ]
            for (merchant, amount) in recurringMerchants {
                for dateText in ["2026-05-01T02:00:00Z", "2026-06-01T02:00:00Z", "2026-07-01T02:00:00Z"] {
                    _ = try await store.addManual(
                        merchant: merchant,
                        amountMinor: Int64(amount),
                        purchasedAt: try XCTUnwrap(formatter.date(from: dateText)),
                        categoryID: nil,
                        note: nil
                    )
                }
            }
            let detectedResult = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions",
                cookie: cookie
            )
            let detected = try Self.decode([ScheduledBillSuggestion].self, from: detectedResult.data)
            XCTAssertEqual(detected.count, 3)
            let confirmedSuggestion = try XCTUnwrap(detected.first)
            let invalidConfirmation = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions/\(confirmedSuggestion.id)/confirm",
                method: "POST",
                cookie: cookie,
                json: Self.scheduledBillJSON(
                    merchantName: confirmedSuggestion.merchantName,
                    expectedAmountMinor: 0,
                    nextDueDate: confirmedSuggestion.nextDueDate,
                    frequency: confirmedSuggestion.frequency.rawValue
                )
            )
            XCTAssertEqual(invalidConfirmation.response.statusCode, 400)
            let suggestionsAfterInvalid = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions",
                cookie: cookie
            )
            XCTAssertTrue(
                try Self.decode([ScheduledBillSuggestion].self, from: suggestionsAfterInvalid.data)
                    .contains(where: { $0.id == confirmedSuggestion.id })
            )
            let confirmed = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions/\(confirmedSuggestion.id)/confirm",
                method: "POST",
                cookie: cookie,
                json: Self.scheduledBillJSON(
                    merchantName: "Edited recurring merchant",
                    expectedAmountMinor: Int(confirmedSuggestion.expectedAmountMinor),
                    nextDueDate: confirmedSuggestion.nextDueDate,
                    frequency: confirmedSuggestion.frequency.rawValue,
                    note: NSNull()
                )
            )
            XCTAssertEqual(confirmed.response.statusCode, 201)
            let defaultSuggestion = try XCTUnwrap(detected.dropFirst().first)
            let defaultConfirmation = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions/\(defaultSuggestion.id)/confirm",
                method: "POST",
                cookie: cookie
            )
            XCTAssertEqual(defaultConfirmation.response.statusCode, 201)
            let dismissedSuggestion = try XCTUnwrap(detected.dropFirst(2).first)
            let dismissed = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions/\(dismissedSuggestion.id)/dismiss",
                method: "POST",
                cookie: cookie
            )
            XCTAssertEqual(dismissed.response.statusCode, 200)
            let afterActions = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions",
                cookie: cookie
            )
            XCTAssertEqual(try Self.decode([ScheduledBillSuggestion].self, from: afterActions.data), [])

            let missingConfirmation = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions/missing/confirm",
                method: "POST",
                cookie: cookie
            )
            XCTAssertEqual(missingConfirmation.response.statusCode, 404)
            let missingDismissal = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bill-suggestions/missing/dismiss",
                method: "POST",
                cookie: cookie
            )
            XCTAssertEqual(missingDismissal.response.statusCode, 404)

            let deleted = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills/\(id)",
                method: "DELETE",
                cookie: cookie
            )
            XCTAssertEqual(deleted.response.statusCode, 200)
            let missingDelete = try await Self.request(
                baseURL: baseURL,
                path: "/api/scheduled-bills/\(id)",
                method: "DELETE",
                cookie: cookie
            )
            XCTAssertEqual(missingDelete.response.statusCode, 404)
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

    private static func scheduledBillJSON(
        merchantName: String = "Phone plan",
        expectedAmountMinor: Int = 3_500,
        nextDueDate: String = "2025-03-15",
        frequency: String = "monthly",
        isEnabled: Bool = true,
        note: Any = "Recurring"
    ) -> [String: Any] {
        [
            "merchantName": merchantName,
            "expectedAmountMinor": expectedAmountMinor,
            "nextDueDate": nextDueDate,
            "frequency": frequency,
            "isEnabled": isEnabled,
            "note": note
        ]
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
