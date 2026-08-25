import CryptoKit
import Foundation
import Security

enum AuthenticationError: LocalizedError {
    case invalidPIN
    case locked(until: Date)
    case invalidPairingToken

    var errorDescription: String? {
        switch self {
        case .invalidPIN: return "PIN 不正确"
        case .locked(let until): return "尝试次数过多，请在 \(until.formatted(date: .omitted, time: .shortened)) 后重试"
        case .invalidPairingToken: return "配对链接无效或已经使用"
        }
    }
}

actor AuthenticationService {
    private struct Session {
        let digest: String
        let expiresAt: Date
    }

    private let keychain: KeychainStore
    private var pairingToken: String
    private var sessions: [String: Session] = [:]
    private var failedAttempts = 0
    private var lockedUntil: Date?

    init(keychain: KeychainStore = .init(service: "com.local.MacSMSLedger")) throws {
        self.keychain = keychain
        if try keychain.string(for: "pin") == nil {
            try keychain.set(String(format: "%06d", Int.random(in: 0...999_999)), for: "pin")
        }
        if try keychain.string(for: "session-secret") == nil {
            try keychain.set(Self.randomToken(bytes: 32), for: "session-secret")
        }
        self.pairingToken = Self.randomToken(bytes: 16)
    }

    func currentPIN() throws -> String {
        guard let pin = try keychain.string(for: "pin") else { throw KeychainError.invalidData }
        return pin
    }

    func resetPIN() throws -> String {
        let pin = String(format: "%06d", Int.random(in: 0...999_999))
        try keychain.set(pin, for: "pin")
        sessions.removeAll()
        failedAttempts = 0
        lockedUntil = nil
        return pin
    }

    func currentPairingToken() -> String { pairingToken }

    func resetPairingToken() -> String {
        pairingToken = Self.randomToken(bytes: 16)
        return pairingToken
    }

    func pair(token: String) throws -> String {
        guard token.utf8.count <= 128, Self.constantTimeEqual(token, pairingToken) else {
            throw AuthenticationError.invalidPairingToken
        }
        pairingToken = Self.randomToken(bytes: 16)
        return try createSession()
    }

    func login(pin: String) throws -> String {
        let now = Date()
        if let lockedUntil, lockedUntil > now { throw AuthenticationError.locked(until: lockedUntil) }
        if let lockedUntil, lockedUntil <= now {
            self.lockedUntil = nil
            failedAttempts = 0
        }
        let isSixASCIIDigits = pin.utf8.count == 6 && pin.utf8.allSatisfy { (48...57).contains($0) }
        guard isSixASCIIDigits, Self.constantTimeEqual(pin, try currentPIN()) else {
            failedAttempts += 1
            if failedAttempts >= 5 {
                let until = now.addingTimeInterval(5 * 60)
                lockedUntil = until
                throw AuthenticationError.locked(until: until)
            }
            throw AuthenticationError.invalidPIN
        }
        failedAttempts = 0
        return try createSession()
    }

    func validate(sessionToken: String?) throws -> Bool {
        guard let sessionToken else { return false }
        let digest = try digest(sessionToken)
        let now = Date()
        sessions = sessions.filter { $0.value.expiresAt > now }
        return sessions.values.contains { Self.constantTimeEqual($0.digest, digest) && $0.expiresAt > now }
    }

    func logout(sessionToken: String?) throws {
        guard let sessionToken else { return }
        let target = try digest(sessionToken)
        sessions = sessions.filter { !Self.constantTimeEqual($0.value.digest, target) }
    }

    /// Invalidates every browser session without changing the user's PIN.
    /// A successful ledger restore calls this so a browser cannot continue
    /// using credentials that pre-date the restored data set.
    func revokeAllSessions() {
        sessions.removeAll()
    }

    private func createSession() throws -> String {
        let token = Self.randomToken(bytes: 32)
        let digest = try digest(token)
        sessions[UUID().uuidString] = Session(digest: digest, expiresAt: Date().addingTimeInterval(12 * 60 * 60))
        return token
    }

    private func digest(_ token: String) throws -> String {
        guard let secret = try keychain.string(for: "session-secret") else { throw KeychainError.invalidData }
        let key = SymmetricKey(data: Data(secret.utf8))
        return HMAC<SHA256>.authenticationCode(for: Data(token.utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func randomToken(bytes count: Int) -> String {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { pointer in
            SecRandomCopyBytes(kSecRandomDefault, count, pointer.baseAddress!)
        }
        precondition(status == errSecSuccess)
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        var difference = UInt8(truncatingIfNeeded: left.count ^ right.count)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            difference |= l ^ r
        }
        return difference == 0
    }
}
