import Foundation

enum TransactionState: String, Codable, CaseIterable, Sendable {
    case pending
    case confirmed
    case ignored
}
enum TransactionKind: String, Codable, Sendable {
    case purchase
    case refund
}

struct ParsedBankTransaction: Equatable, Sendable {
    let cardLast4: String
    let paymentMethod: String
    let purchasedAt: Date
    let merchantRaw: String
    let amountMinor: Int64
    let currency: String
}

struct SourceMessage: Equatable, Sendable {
    let rowID: Int64
    let guid: String
    let sender: String?
    let text: String
    let receivedAt: Date
}

struct LedgerTransaction: Codable, Identifiable, Sendable {
    let id: String
    let sourceGUID: String?
    var state: TransactionState
    var kind: TransactionKind
    var cardLast4: String?
    var paymentMethod: String?
    var purchasedAt: Date
    var merchantRaw: String
    var merchantNormalized: String
    var amountMinor: Int64
    var currency: String
    var categoryID: Int64?
    var categoryName: String?
    var note: String?
    let createdAt: Date
    var updatedAt: Date
}

struct LedgerCategory: Codable, Identifiable, Sendable {
    let id: Int64
    let name: String
    let color: String
}

struct DashboardSummary: Codable, Sendable {
    let month: String
    let confirmedExpenseMinor: Int64
    let pendingCount: Int
    let transactionCount: Int
    let byCategory: [CategoryTotal]
}

struct CategoryTotal: Codable, Sendable {
    let category: String
    let amountMinor: Int64
}

struct ImportResult: Equatable, Sendable {
    let wasNew: Bool
    let parsed: Bool
}

enum LedgerError: LocalizedError {
    case database(String)
    case notFound
    case invalidState
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .database(let message): return "账本数据库错误：\(message)"
        case .notFound: return "未找到记录"
        case .invalidState: return "当前记录状态不允许此操作"
        case .invalidInput(let message): return message
        }
    }
}
