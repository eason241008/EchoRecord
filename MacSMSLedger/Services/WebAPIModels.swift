import Foundation

struct APIMessage: Codable, Sendable {
    let message: String
}
struct AuthenticationStatusResponse: Codable, Sendable {
    let authenticated: Bool
}

struct LoginRequest: Codable, Sendable {
    let pin: String
}

struct ConfirmTransactionRequest: Codable, Sendable {
    let categoryID: Int64?
    let merchantNormalized: String?
    let createRule: Bool
    let rememberMerchant: Bool?
}

struct MobileLedgerInfo: Codable, Sendable {
    let ledgerID: UUID
    let version: Int

    init(ledgerID: UUID) {
        self.ledgerID = ledgerID
        self.version = 1
    }
}

struct MobileManualRequest: Codable, Sendable {
    let ledgerID: UUID
    let id: UUID
    let merchant: String
    let amountMinor: Int64
    let purchasedDate: String
    let categoryID: Int64?
    let note: String?
}

struct TransactionInput: Codable, Sendable {
    let merchant: String
    let amountMinor: Int64
    /// Bundled web clients send a ledger-local calendar date. `purchasedAt`
    /// remains accepted for compatibility with older clients.
    let purchasedDate: String?
    let purchasedAt: Date?
    let categoryID: Int64?
    let note: String?
    let rememberMerchant: Bool?
}

struct CreateResponse: Codable, Sendable {
    let id: String
}

struct ScheduledBillRequest: Codable, Sendable {
    let merchantName: String
    let expectedAmountMinor: Int64
    let nextDueDate: String
    let frequency: ScheduledBillFrequency
    let isEnabled: Bool
    let note: String?
}
