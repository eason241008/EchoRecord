#if DEBUG
    import XCTest
    @testable import MacSMSLedger

    extension WebAPIIntegrationTests {
        func testRealMobileClientRoundTrip() async throws {
            try await withTestServer { baseURL, store, auth, _ in
                let day = Date()
                for index in 0..<201 {
                    _ = try await store.addManual(
                        merchant: "Shop \(index)", amountMinor: 100, purchasedAt: day, categoryID: nil, note: nil)
                }
                for i in 1...2 {
                    _ = try await store.importMessage(
                        SourceMessage(
                            rowID: Int64(i), guid: "sms-\(i)", sender: "95566",
                            text: "您的信用卡5333VISA Apple Pay于2026年08月13日，在Cafe\(i)消费AUD9.45元。【中国银行】", receivedAt: day))
                }
                let pin = try await auth.currentPIN()
                let port = try XCTUnwrap(baseURL.port)
                let id = try await Self.runMobileScenario(port: port, pin: pin)
                let records = try await store.transactions(state: .confirmed)
                XCTAssertEqual(records.count, 203)
                XCTAssertEqual(records.first { $0.id == id }?.amountMinor, 1350)
                XCTAssertTrue(records.contains { $0.merchantNormalized == "咖啡店" && $0.sourceGUID != nil })
                let ignored = try await store.transactions(state: .ignored)
                XCTAssertEqual(ignored.count, 1)
            }
        }

        @MainActor
        private static func runMobileScenario(port: Int, pin: String) async throws -> String {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let phone = MobileStore(file: file, makeRemote: { _ in try LedgerClient(testingPort: port) })
            try phone.add(merchant: "午餐", amountMinor: 1350, date: Date(), categoryID: nil, note: "iPhone")
            let id = try XCTUnwrap(phone.queuedIDs.first)
            let paired = await phone.connect(address: "localhost", pin: pin)
            XCTAssertTrue(paired, phone.errorMessage ?? "")
            XCTAssertEqual(phone.confirmed.count, 202)
            XCTAssertEqual(phone.pending.count, 2)
            XCTAssertTrue(phone.queuedIDs.isEmpty)
            let category = try XCTUnwrap(phone.categories.first)
            let confirmed = await phone.confirm(
                try XCTUnwrap(phone.pending.first), merchant: "咖啡店", categoryID: category.id)
            XCTAssertTrue(confirmed, phone.errorMessage ?? "")
            let ignored = await phone.ignore(try XCTUnwrap(phone.pending.first))
            XCTAssertTrue(ignored, phone.errorMessage ?? "")
            await phone.sync()
            let offline = MobileStore(file: file)
            XCTAssertEqual(offline.confirmed.count, 203)
            XCTAssertTrue(offline.pending.isEmpty)
            XCTAssertTrue(offline.confirmed.contains { $0.categoryID == category.id && $0.merchantNormalized == "咖啡店" })
            await phone.disconnect()
            return id
        }
    }
#endif
