import XCTest
@testable import MacSMSLedger

final class AuthenticationServiceTests: XCTestCase {
    func testPairingTokenIsSingleUseAndSessionCanBeRevoked() async throws {
        let keychain = KeychainStore(service: "MacSMSLedgerTests.\(UUID().uuidString)")
        defer { try? keychain.removeAll() }
        try keychain.set("123456", for: "pin")
        try keychain.set("test-secret", for: "session-secret")
        let authentication = try AuthenticationService(keychain: keychain)
        let pairing = await authentication.currentPairingToken()
        let session = try await authentication.pair(token: pairing)

        let initiallyValid = try await authentication.validate(sessionToken: session)
        XCTAssertTrue(initiallyValid)
        do {
            _ = try await authentication.pair(token: pairing)
            XCTFail("一次性配对令牌不应被重复使用")
        } catch is AuthenticationError { }

        try await authentication.logout(sessionToken: session)
        let validAfterLogout = try await authentication.validate(sessionToken: session)
        XCTAssertFalse(validAfterLogout)
    }

    func testPINLogin() async throws {
        let keychain = KeychainStore(service: "MacSMSLedgerTests.\(UUID().uuidString)")
        defer { try? keychain.removeAll() }
        try keychain.set("654321", for: "pin")
        try keychain.set("test-secret", for: "session-secret")
        let authentication = try AuthenticationService(keychain: keychain)

        do {
            _ = try await authentication.login(pin: "000000")
            XCTFail("错误 PIN 不应登录")
        } catch AuthenticationError.invalidPIN { }
        let session = try await authentication.login(pin: "654321")
        let valid = try await authentication.validate(sessionToken: session)
        XCTAssertTrue(valid)
    }

    func testFiveInvalidPINsTriggerLockout() async throws {
        let keychain = KeychainStore(service: "MacSMSLedgerTests.\(UUID().uuidString)")
        defer { try? keychain.removeAll() }
        try keychain.set("123456", for: "pin")
        try keychain.set("test-secret", for: "session-secret")
        let authentication = try AuthenticationService(keychain: keychain)

        for attempt in 1...5 {
            do {
                _ = try await authentication.login(pin: "000000")
                XCTFail("错误 PIN 不应登录")
            } catch AuthenticationError.locked(_) {
                XCTAssertEqual(attempt, 5)
            } catch AuthenticationError.invalidPIN {
                XCTAssertLessThan(attempt, 5)
            }
        }
        do {
            _ = try await authentication.login(pin: "123456")
            XCTFail("锁定期间即使 PIN 正确也不应登录")
        } catch AuthenticationError.locked(_) { }
    }
}
