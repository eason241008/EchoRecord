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
    let monthlyMinor: Int64
    let rolloverEnabled: Bool
    let goalMinor: Int64?
    let goalMonth: String?

    var monthlyLimitMinor: Int64 { monthlyMinor }

    init(
        categoryID: Int64,
        monthlyMinor: Int64,
        rolloverEnabled: Bool = false,
        goalMinor: Int64? = nil,
        goalMonth: String? = nil
    ) {
        self.categoryID = categoryID
        self.monthlyMinor = monthlyMinor
        self.rolloverEnabled = rolloverEnabled
        self.goalMinor = goalMinor
        self.goalMonth = goalMonth
    }

    init(categoryID: Int64, monthlyLimitMinor: Int64) {
        self.init(categoryID: categoryID, monthlyMinor: monthlyLimitMinor)
    }

    private enum CodingKeys: String, CodingKey {
        case categoryID, monthlyMinor, monthlyLimitMinor, rolloverEnabled, goalMinor, goalMonth
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        categoryID = try values.decode(Int64.self, forKey: .categoryID)
        monthlyMinor = try values.decodeIfPresent(Int64.self, forKey: .monthlyMinor)
            ?? values.decode(Int64.self, forKey: .monthlyLimitMinor)
        rolloverEnabled = try values.decodeIfPresent(Bool.self, forKey: .rolloverEnabled) ?? false
        goalMinor = try values.decodeIfPresent(Int64.self, forKey: .goalMinor)
        goalMonth = try values.decodeIfPresent(String.self, forKey: .goalMonth)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(categoryID, forKey: .categoryID)
        try values.encode(monthlyMinor, forKey: .monthlyMinor)
        try values.encode(rolloverEnabled, forKey: .rolloverEnabled)
        try values.encodeIfPresent(goalMinor, forKey: .goalMinor)
        try values.encodeIfPresent(goalMonth, forKey: .goalMonth)
    }
}

struct CategoryBudget: Codable, Equatable, Sendable {
    let categoryID: Int64
    let categoryName: String
    let monthlyMinor: Int64
    let rolloverEnabled: Bool
    let rolloverStartMonth: String?
    let goalMinor: Int64?
    let goalMonth: String?
    let goalStartMonth: String?

    var monthlyLimitMinor: Int64 { monthlyMinor }

    init(
        categoryID: Int64,
        categoryName: String,
        monthlyMinor: Int64,
        rolloverEnabled: Bool = false,
        rolloverStartMonth: String? = nil,
        goalMinor: Int64? = nil,
        goalMonth: String? = nil,
        goalStartMonth: String? = nil
    ) {
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.monthlyMinor = monthlyMinor
        self.rolloverEnabled = rolloverEnabled
        self.rolloverStartMonth = rolloverStartMonth
        self.goalMinor = goalMinor
        self.goalMonth = goalMonth
        self.goalStartMonth = goalStartMonth
    }

    init(categoryID: Int64, categoryName: String, monthlyLimitMinor: Int64) {
        self.init(categoryID: categoryID, categoryName: categoryName, monthlyMinor: monthlyLimitMinor)
    }

    private enum CodingKeys: String, CodingKey {
        case categoryID, categoryName, monthlyMinor, monthlyLimitMinor
        case rolloverEnabled, rolloverStartMonth, goalMinor, goalMonth, goalStartMonth
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        categoryID = try values.decode(Int64.self, forKey: .categoryID)
        categoryName = try values.decode(String.self, forKey: .categoryName)
        monthlyMinor = try values.decodeIfPresent(Int64.self, forKey: .monthlyMinor)
            ?? values.decode(Int64.self, forKey: .monthlyLimitMinor)
        rolloverEnabled = try values.decodeIfPresent(Bool.self, forKey: .rolloverEnabled) ?? false
        rolloverStartMonth = try values.decodeIfPresent(String.self, forKey: .rolloverStartMonth)
        goalMinor = try values.decodeIfPresent(Int64.self, forKey: .goalMinor)
        goalMonth = try values.decodeIfPresent(String.self, forKey: .goalMonth)
        goalStartMonth = try values.decodeIfPresent(String.self, forKey: .goalStartMonth)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(categoryID, forKey: .categoryID)
        try values.encode(categoryName, forKey: .categoryName)
        try values.encode(monthlyMinor, forKey: .monthlyMinor)
        try values.encode(rolloverEnabled, forKey: .rolloverEnabled)
        try values.encodeIfPresent(rolloverStartMonth, forKey: .rolloverStartMonth)
        try values.encodeIfPresent(goalMinor, forKey: .goalMinor)
        try values.encodeIfPresent(goalMonth, forKey: .goalMonth)
        try values.encodeIfPresent(goalStartMonth, forKey: .goalStartMonth)
    }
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
    let scheduledRemainingMinor: Int64
    let projectedMonthEndRemainingMinor: Int64?
    let byCategory: [CategoryTotal]
    let scheduledOccurrences: [ScheduledBillOccurrence]
    let trend: [MonthlyTrendPoint]
}

struct CategoryTotal: Codable, Sendable {
    let categoryID: Int64?
    let category: String
    let amountMinor: Int64
    let budgetMinor: Int64?
    let rolloverMinor: Int64
    let availableMinor: Int64?
    let remainingMinor: Int64?
    let goal: BudgetGoalProgress?
    let merchants: [MerchantTotal]
}

struct BudgetGoalProgress: Codable, Equatable, Sendable {
    let targetMinor: Int64
    let targetMonth: String?
    let plannedMinor: Int64
    let remainingMinor: Int64
    let suggestedMonthlyMinor: Int64
}

enum ScheduledBillFrequency: String, Codable, CaseIterable, Sendable {
    case weekly
    case monthly
    case yearly
}

struct ScheduledBill: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let merchantKey: String
    let merchantName: String
    let expectedAmountMinor: Int64
    let frequency: ScheduledBillFrequency
    let nextDueDate: String
    let isEnabled: Bool
    let note: String?
    let createdAt: Date
    let updatedAt: Date
}

struct ScheduledBillSuggestion: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let merchantKey: String
    let merchantName: String
    let expectedAmountMinor: Int64
    let frequency: ScheduledBillFrequency
    let nextDueDate: String
    let sampleCount: Int
}

struct ScheduledBillOccurrence: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(billID):\(dueDate)" }
    let billID: String
    let merchantName: String
    let expectedAmountMinor: Int64
    let dueDate: String
    let isPaid: Bool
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
    static let currentSchemaVersion = 2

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
    let budgetSnapshots: [BudgetSnapshotBackup]?
    let scheduledBills: [ScheduledBill]?
    let dismissedScheduledBillMerchantKeys: [String]?
}

struct BudgetSnapshotBackup: Codable, Equatable, Sendable {
    let month: String
    let monthlyTotalMinor: Int64?
    let categories: [CategoryBudget]
    let createdAt: Date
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
