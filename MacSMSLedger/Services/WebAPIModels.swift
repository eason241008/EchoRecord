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
}

struct ManualTransactionRequest: Codable, Sendable {
    let merchant: String
    let amountMinor: Int64
    let purchasedAt: Date
    let categoryID: Int64?
    let note: String?
}

struct UpdateTransactionRequest: Codable, Sendable {
    let merchant: String
    let amountMinor: Int64
    let purchasedAt: Date
    let categoryID: Int64?
    let note: String?
}

struct CreateResponse: Codable, Sendable {
    let id: String
}
