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
    let guid: String?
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

struct TransactionPage: Codable, Sendable {
    let items: [LedgerTransaction]
    let nextCursor: String?
}

struct LedgerCategory: Codable, Identifiable, Sendable {
    let id: Int64
    let name: String
    let color: String
}

struct CategoryBudgetInput: Codable, Equatable, Sendable {
    let categoryID: Int64
    let monthlyLimitMinor: Int64
}

struct CategoryBudget: Codable, Equatable, Sendable {
    let categoryID: Int64
    let categoryName: String
    let monthlyLimitMinor: Int64
}

struct BudgetConfiguration: Codable, Equatable, Sendable {
    let monthlyTotalMinor: Int64?
    let categories: [CategoryBudget]
}

struct DashboardSummary: Codable, Sendable {
    let month: String
    let availableMonths: [String]
    let confirmedExpenseMinor: Int64
    let pendingCount: Int
    let transactionCount: Int
    let totalBudgetMinor: Int64?
    let remainingMinor: Int64?
    let byCategory: [CategoryTotal]
    let trend: [MonthlyTrendPoint]
}

struct CategoryTotal: Codable, Sendable {
    let categoryID: Int64?
    let category: String
    let amountMinor: Int64
    let budgetMinor: Int64?
    let remainingMinor: Int64?
    let merchants: [MerchantTotal]
}

struct MerchantTotal: Codable, Equatable, Sendable {
    let merchant: String
    let amountMinor: Int64
    let transactionCount: Int
}

struct MonthlyTrendPoint: Codable, Equatable, Sendable {
    let month: String
    let expenseMinor: Int64
    let transactionCount: Int
    let totalBudgetMinor: Int64?
}

struct ImportResult: Equatable, Sendable {
    let wasNew: Bool
    let parsed: Bool
}

struct ScanCheckpoint: Equatable, Sendable {
    let cursor: Int64
    let revision: Int64
}

struct BatchImportResult: Equatable, Sendable {
    let imported: Int
    let recognized: Int
    let lastScannedRowID: Int64
}

struct LedgerBackup: Codable, Sendable {
    static let formatIdentifier = "echorecord-backup"
    static let currentSchemaVersion = 1

    let format: String
    let schemaVersion: Int
    let appVersion: String
    let exportedAt: Date
    let payload: LedgerBackupPayload
}

struct LedgerBackupPayload: Codable, Sendable {
    let metadata: LedgerBackupMetadata
    let categories: [LedgerCategory]
    let merchantRules: [MerchantRuleBackup]
    let merchantAliases: [MerchantAliasBackup]?
    let importedMessages: [ImportedMessageBackup]
    let transactions: [LedgerTransaction]
    let budgets: BudgetConfiguration
}

struct MerchantAliasBackup: Codable, Sendable {
    let merchantKey: String
    let displayName: String
    let updatedAt: Date
}

struct LedgerBackupMetadata: Codable, Sendable {
    let lastScannedRowID: Int64
}

struct MerchantRuleBackup: Codable, Sendable {
    let id: Int64
    let merchantKey: String
    let categoryID: Int64
}

struct ImportedMessageBackup: Codable, Sendable {
    let id: Int64
    let sourceGUID: String
    let sourceRowID: Int64
    let sender: String?
    let bodyHash: String
    let dedupeFingerprint: String?
    let rawText: String
    let receivedAt: Date
    let parseStatus: String
    let errorText: String?
}

enum LedgerError: LocalizedError {
    case database(String)
    case notFound
    case invalidState
    case invalidInput(String)
    case staleDataset
    case unsupportedBackupVersion(Int)

    var errorDescription: String? {
        switch self {
        case .database(let message): return "账本数据库错误：\(message)"
        case .notFound: return "未找到记录"
        case .invalidState: return "当前记录状态不允许此操作"
        case .invalidInput(let message): return message
        case .staleDataset: return "账本已被恢复，当前扫描批次已过期"
        case .unsupportedBackupVersion(let version): return "不支持的备份版本：\(version)"
        }
    }
}
