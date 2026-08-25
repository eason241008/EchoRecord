import CryptoKit
import Foundation

actor LedgerStore {
    private static let databaseSchemaVersion = 3
    private static let maximumBackupSize = 50 * 1_024 * 1_024

    private let database: SQLiteConnection
    private let parser: BankMessageParser
    private let isoFormatter: ISO8601DateFormatter
    private let calendar: Calendar

    init(databaseURL: URL, parser: BankMessageParser = BankMessageParser()) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        self.database = try SQLiteConnection(url: databaseURL)
        self.parser = parser
        self.isoFormatter = ISO8601DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney") ?? .current
        self.calendar = calendar
        try Self.migrate(database)
        _ = try reprocessUnrecognizedMessages()
    }

    /// Closes the app-owned SQLite connection during controlled shutdown or
    /// before a test removes its temporary database directory.
    func close() {
        database.close()
    }

    private static func migrate(_ database: SQLiteConnection) throws {
        try database.execute("PRAGMA journal_mode=WAL")
        try database.execute("PRAGMA foreign_keys=ON")
        let existingVersion = try database.userVersion
        guard existingVersion <= databaseSchemaVersion else {
            throw LedgerError.database("数据库版本 \(existingVersion) 高于当前应用支持的版本")
        }

        try database.inTransaction {
            try database.execute("""
            CREATE TABLE IF NOT EXISTS metadata (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS imported_messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_guid TEXT NOT NULL UNIQUE,
                source_rowid INTEGER NOT NULL UNIQUE,
                sender TEXT,
                body_hash TEXT NOT NULL,
                dedupe_fingerprint TEXT,
                raw_text TEXT NOT NULL,
                received_at TEXT NOT NULL,
                parse_status TEXT NOT NULL CHECK(parse_status IN ('recognized', 'unrecognized')),
                error_text TEXT
            );
            CREATE TABLE IF NOT EXISTS categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE,
                color TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS merchant_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                merchant_key TEXT NOT NULL UNIQUE,
                category_id INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS merchant_aliases (
                merchant_key TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS transactions (
                id TEXT PRIMARY KEY,
                source_guid TEXT UNIQUE REFERENCES imported_messages(source_guid) ON DELETE SET NULL,
                state TEXT NOT NULL CHECK(state IN ('pending', 'confirmed', 'ignored')),
                kind TEXT NOT NULL CHECK(kind IN ('purchase', 'refund')),
                card_last4 TEXT,
                payment_method TEXT,
                purchased_at TEXT NOT NULL,
                merchant_raw TEXT NOT NULL,
                merchant_normalized TEXT NOT NULL,
                amount_minor INTEGER NOT NULL CHECK(amount_minor >= 0),
                currency TEXT NOT NULL CHECK(currency = 'AUD'),
                category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
                note TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS budget_settings (
                id INTEGER PRIMARY KEY CHECK(id = 1),
                monthly_total_minor INTEGER CHECK(monthly_total_minor > 0),
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS category_budgets (
                category_id INTEGER PRIMARY KEY REFERENCES categories(id) ON DELETE CASCADE,
                monthly_limit_minor INTEGER NOT NULL CHECK(monthly_limit_minor > 0),
                updated_at TEXT NOT NULL
            );
            """)

            if try !database.columnExists("dedupe_fingerprint", in: "imported_messages") {
                try database.execute("ALTER TABLE imported_messages ADD COLUMN dedupe_fingerprint TEXT")
            }
            try database.execute("""
            CREATE UNIQUE INDEX IF NOT EXISTS idx_imported_messages_fingerprint
                ON imported_messages(dedupe_fingerprint) WHERE dedupe_fingerprint IS NOT NULL;
            CREATE INDEX IF NOT EXISTS idx_transactions_state_date_id
                ON transactions(state, purchased_at DESC, id DESC);
            INSERT OR IGNORE INTO metadata(key, value) VALUES('dataset_revision', '0');
            """)

            let defaults = [
                ("餐饮", "#EF4444"), ("交通", "#F59E0B"), ("购物", "#8B5CF6"),
                ("账单", "#3B82F6"), ("娱乐", "#EC4899"), ("医疗", "#10B981"),
                ("教育", "#06B6D4"), ("旅行", "#6366F1"), ("其他", "#64748B")
            ]
            let statement = try database.prepare("INSERT OR IGNORE INTO categories(name, color) VALUES(?, ?)")
            for item in defaults {
                try statement.bind(item.0, at: 1).bind(item.1, at: 2)
                _ = try statement.step()
                statement.reset()
            }
            try database.setUserVersion(databaseSchemaVersion)
        }
    }

    func scanCheckpoint() throws -> ScanCheckpoint {
        ScanCheckpoint(cursor: try lastScannedRowIDLocked(), revision: try datasetRevisionLocked())
    }

    func lastScannedRowID() throws -> Int64 {
        try lastScannedRowIDLocked()
    }

    func setLastScannedRowID(_ rowID: Int64) throws {
        try setMetadataValue(String(rowID), for: "last_scanned_rowid")
    }

    func importBatch(
        _ candidates: [SourceMessage],
        advancingCursorTo rowID: Int64,
        expectedRevision: Int64
    ) throws -> BatchImportResult {
        try database.inTransaction {
            guard try datasetRevisionLocked() == expectedRevision else { throw LedgerError.staleDataset }
            let currentCursor = try lastScannedRowIDLocked()
            guard rowID >= currentCursor,
                  candidates.allSatisfy({ $0.rowID > currentCursor && $0.rowID <= rowID }) else {
                throw LedgerError.invalidInput("扫描游标不能倒退")
            }
            var imported = 0
            var recognized = 0
            for message in candidates {
                let result = try importMessageLocked(message)
                if result.wasNew { imported += 1 }
                if result.parsed { recognized += 1 }
            }
            try setMetadataValue(String(rowID), for: "last_scanned_rowid")
            return BatchImportResult(imported: imported, recognized: recognized, lastScannedRowID: rowID)
        }
    }

    func importMessage(_ message: SourceMessage) throws -> ImportResult {
        try database.inTransaction { try importMessageLocked(message) }
    }

    private func importMessageLocked(_ message: SourceMessage) throws -> ImportResult {
        let bodyHash = Self.sha256(message.text)
        let stableGUID = message.guid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStableGUID = stableGUID?.isEmpty == false
        let fingerprint = hasStableGUID ? nil : Self.messageFingerprint(
            sender: message.sender,
            bodyHash: bodyHash,
            receivedAt: message.receivedAt
        )
        let sourceGUID = hasStableGUID ? stableGUID! : "missing-\(fingerprint!)"

        let exists: SQLiteStatement
        if let fingerprint {
            exists = try database.prepare("SELECT 1 FROM imported_messages WHERE source_rowid = ? OR dedupe_fingerprint = ? LIMIT 1")
            try exists.bind(message.rowID, at: 1).bind(fingerprint, at: 2)
        } else {
            exists = try database.prepare("SELECT 1 FROM imported_messages WHERE source_guid = ? OR source_rowid = ? LIMIT 1")
            try exists.bind(sourceGUID, at: 1).bind(message.rowID, at: 2)
        }
        if try exists.step() { return ImportResult(wasNew: false, parsed: false) }

        let parsed = parser.parse(message.text)
        let imported = try database.prepare("""
            INSERT INTO imported_messages(
                source_guid, source_rowid, sender, body_hash, dedupe_fingerprint,
                raw_text, received_at, parse_status, error_text
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        try imported.bind(sourceGUID, at: 1)
            .bind(message.rowID, at: 2)
            .bind(message.sender, at: 3)
            .bind(bodyHash, at: 4)
            .bind(fingerprint, at: 5)
            .bind(message.text, at: 6)
            .bind(isoFormatter.string(from: message.receivedAt), at: 7)
            .bind(parsed == nil ? "unrecognized" : "recognized", at: 8)
            .bind(parsed == nil ? "不符合当前中国银行消费短信格式" : nil, at: 9)
        _ = try imported.step()

        if let parsed { try insertParsedTransaction(parsed, sourceGUID: sourceGUID) }
        return ImportResult(wasNew: true, parsed: parsed != nil)
    }

    /// Parser support can expand after a message was first scanned. Revisit only
    /// retained unrecognized bank candidates so an app update can recover them
    /// without rewinding the Messages cursor or duplicating existing transactions.
    func reprocessUnrecognizedMessages() throws -> Int {
        try database.inTransaction {
            let statement = try database.prepare("""
                SELECT source_guid, raw_text
                FROM imported_messages
                WHERE parse_status = 'unrecognized'
                ORDER BY source_rowid ASC
            """)
            var recovered: [(sourceGUID: String, parsed: ParsedBankTransaction)] = []
            while try statement.step() {
                guard let sourceGUID = statement.string(at: 0),
                      let rawText = statement.string(at: 1),
                      let parsed = parser.parse(rawText)
                else { continue }
                recovered.append((sourceGUID, parsed))
            }

            var inserted = 0
            for item in recovered {
                let existing = try database.prepare("SELECT 1 FROM transactions WHERE source_guid = ? LIMIT 1")
                try existing.bind(item.sourceGUID, at: 1)
                if try !existing.step() {
                    try insertParsedTransaction(item.parsed, sourceGUID: item.sourceGUID)
                    inserted += 1
                }
                let update = try database.prepare("""
                    UPDATE imported_messages
                    SET parse_status = 'recognized', error_text = NULL
                    WHERE source_guid = ?
                """)
                try update.bind(item.sourceGUID, at: 1)
                _ = try update.step()
            }
            return inserted
        }
    }

    private func insertParsedTransaction(_ parsed: ParsedBankTransaction, sourceGUID: String) throws {
        let merchantKey = Self.merchantKey(parsed.merchantRaw)
        let categoryID = try categoryForMerchant(key: merchantKey)
        let merchantDisplayName = try merchantDisplayName(for: merchantKey) ?? parsed.merchantRaw
        let now = isoFormatter.string(from: Date())
        let transaction = try database.prepare("""
            INSERT INTO transactions(
                id, source_guid, state, kind, card_last4, payment_method, purchased_at,
                merchant_raw, merchant_normalized, amount_minor, currency, category_id,
                note, created_at, updated_at
            ) VALUES(?, ?, 'pending', 'purchase', ?, ?, ?, ?, ?, ?, 'AUD', ?, NULL, ?, ?)
        """)
        try transaction.bind(UUID().uuidString, at: 1)
            .bind(sourceGUID, at: 2)
            .bind(parsed.cardLast4, at: 3)
            .bind(parsed.paymentMethod, at: 4)
            .bind(isoFormatter.string(from: parsed.purchasedAt), at: 5)
            .bind(parsed.merchantRaw, at: 6)
            .bind(merchantDisplayName, at: 7)
            .bind(parsed.amountMinor, at: 8)
            .bind(categoryID, at: 9)
            .bind(now, at: 10)
            .bind(now, at: 11)
        _ = try transaction.step()
    }

    func pendingCount() throws -> Int {
        let statement = try database.prepare("SELECT COUNT(*) FROM transactions WHERE state = 'pending'")
        _ = try statement.step()
        return statement.int(at: 0)
    }

    func categories() throws -> [LedgerCategory] {
        let statement = try database.prepare("SELECT id, name, color FROM categories ORDER BY id")
        var result: [LedgerCategory] = []
        while try statement.step() {
            result.append(.init(
                id: statement.int64(at: 0),
                name: statement.string(at: 1) ?? "",
                color: statement.string(at: 2) ?? "#64748B"
            ))
        }
        return result
    }

    func transactions(state: TransactionState? = nil, limit: Int = 500) throws -> [LedgerTransaction] {
        guard limit > 0 else { return [] }
        let sql = Self.transactionSelect + (state == nil
            ? " ORDER BY t.purchased_at DESC, t.id DESC LIMIT ?"
            : " WHERE t.state = ? ORDER BY t.purchased_at DESC, t.id DESC LIMIT ?")
        let statement = try database.prepare(sql)
        if let state {
            try statement.bind(state.rawValue, at: 1).bind(limit, at: 2)
        } else {
            try statement.bind(limit, at: 1)
        }
        var result: [LedgerTransaction] = []
        while try statement.step() { result.append(try decodeTransaction(statement)) }
        return result
    }

    func paginatedTransactions(
        state: TransactionState,
        limit: Int = 50,
        cursor: String? = nil,
        from: Date? = nil,
        before: Date? = nil
    ) throws -> TransactionPage {
        guard (1...200).contains(limit) else { throw LedgerError.invalidInput("每页数量必须介于 1 到 200") }
        if let from, let before, from >= before { throw LedgerError.invalidInput("日期范围无效") }
        let decodedCursor = try cursor.map(Self.decodePageCursor)

        var conditions = ["t.state = ?"]
        if from != nil { conditions.append("t.purchased_at >= ?") }
        if before != nil { conditions.append("t.purchased_at < ?") }
        if decodedCursor != nil {
            conditions.append("(t.purchased_at < ? OR (t.purchased_at = ? AND t.id < ?))")
        }
        let statement = try database.prepare(
            Self.transactionSelect + " WHERE " + conditions.joined(separator: " AND ")
                + " ORDER BY t.purchased_at DESC, t.id DESC LIMIT ?"
        )
        var index: Int32 = 1
        try statement.bind(state.rawValue, at: index); index += 1
        if let from { try statement.bind(isoFormatter.string(from: from), at: index); index += 1 }
        if let before { try statement.bind(isoFormatter.string(from: before), at: index); index += 1 }
        if let decodedCursor {
            try statement.bind(decodedCursor.purchasedAt, at: index); index += 1
            try statement.bind(decodedCursor.purchasedAt, at: index); index += 1
            try statement.bind(decodedCursor.id, at: index); index += 1
        }
        try statement.bind(limit + 1, at: index)

        var items: [LedgerTransaction] = []
        while try statement.step() { items.append(try decodeTransaction(statement)) }
        let hasMore = items.count > limit
        if hasMore { items.removeLast() }
        let nextCursor = hasMore ? try items.last.map(Self.encodePageCursor) : nil
        return TransactionPage(items: items, nextCursor: nextCursor)
    }

    func confirm(
        id: String,
        categoryID: Int64?,
        merchantNormalized: String?,
        createRule: Bool,
        rememberMerchant: Bool = false
    ) throws {
        let current = try transaction(id: id)
        guard current.state == .pending else { throw LedgerError.invalidState }
        let normalized = merchantNormalized?.trimmingCharacters(in: .whitespacesAndNewlines)
        let merchant = normalized?.isEmpty == false ? normalized! : current.merchantRaw
        let now = isoFormatter.string(from: Date())
        try database.inTransaction {
            if rememberMerchant, current.sourceGUID != nil {
                try saveMerchantAlias(rawMerchant: current.merchantRaw, displayName: merchant, updatedAt: now)
            }
            let update = try database.prepare("""
                UPDATE transactions SET state = 'confirmed', category_id = ?, merchant_normalized = ?, updated_at = ? WHERE id = ?
            """)
            try update.bind(categoryID, at: 1).bind(merchant, at: 2).bind(now, at: 3).bind(id, at: 4)
            _ = try update.step()
            if createRule, let categoryID {
                let rule = try database.prepare("""
                    INSERT INTO merchant_rules(merchant_key, category_id) VALUES(?, ?)
                    ON CONFLICT(merchant_key) DO UPDATE SET category_id = excluded.category_id
                """)
                try rule.bind(Self.merchantKey(current.merchantRaw), at: 1).bind(categoryID, at: 2)
                _ = try rule.step()
            }
        }
    }

    func ignore(id: String) throws {
        let statement = try database.prepare("UPDATE transactions SET state = 'ignored', updated_at = ? WHERE id = ? AND state = 'pending'")
        try statement.bind(isoFormatter.string(from: Date()), at: 1).bind(id, at: 2)
        _ = try statement.step()
        guard sqliteChanges() > 0 else { throw LedgerError.invalidState }
    }

    func addManual(merchant: String, amountMinor: Int64, purchasedAt: Date, categoryID: Int64?, note: String?) throws -> String {
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMerchant.isEmpty else { throw LedgerError.invalidInput("商户不能为空") }
        guard amountMinor > 0 else { throw LedgerError.invalidInput("金额必须大于零") }
        let id = UUID().uuidString
        let now = isoFormatter.string(from: Date())
        let statement = try database.prepare("""
            INSERT INTO transactions(
                id, source_guid, state, kind, card_last4, payment_method, purchased_at,
                merchant_raw, merchant_normalized, amount_minor, currency, category_id,
                note, created_at, updated_at
            ) VALUES(?, NULL, 'confirmed', 'purchase', NULL, '手动', ?, ?, ?, ?, 'AUD', ?, ?, ?, ?)
        """)
        try statement.bind(id, at: 1)
            .bind(isoFormatter.string(from: purchasedAt), at: 2)
            .bind(cleanMerchant, at: 3)
            .bind(cleanMerchant, at: 4)
            .bind(amountMinor, at: 5)
            .bind(categoryID, at: 6)
            .bind(note, at: 7)
            .bind(now, at: 8)
            .bind(now, at: 9)
        _ = try statement.step()
        return id
    }

    func updateTransaction(
        id: String,
        merchant: String,
        amountMinor: Int64,
        purchasedAt: Date,
        categoryID: Int64?,
        note: String?,
        rememberMerchant: Bool = false
    ) throws {
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMerchant.isEmpty, amountMinor > 0 else { throw LedgerError.invalidInput("商户和金额无效") }
        let current = try transaction(id: id)
        guard current.state == .confirmed else { throw LedgerError.notFound }
        let now = isoFormatter.string(from: Date())
        try database.inTransaction {
            if rememberMerchant, current.sourceGUID != nil {
                try saveMerchantAlias(rawMerchant: current.merchantRaw, displayName: cleanMerchant, updatedAt: now)
            }
            let statement = try database.prepare("""
                UPDATE transactions SET merchant_normalized = ?, amount_minor = ?, purchased_at = ?, category_id = ?, note = ?, updated_at = ?
                WHERE id = ? AND state = 'confirmed'
            """)
            try statement.bind(cleanMerchant, at: 1)
                .bind(amountMinor, at: 2)
                .bind(isoFormatter.string(from: purchasedAt), at: 3)
                .bind(categoryID, at: 4)
                .bind(note, at: 5)
                .bind(now, at: 6)
                .bind(id, at: 7)
            _ = try statement.step()
            guard sqliteChanges() > 0 else { throw LedgerError.notFound }
        }
    }

    func deleteTransaction(id: String) throws {
        try database.inTransaction {
            let lookup = try database.prepare("SELECT source_guid FROM transactions WHERE id = ?")
            try lookup.bind(id, at: 1)
            guard try lookup.step() else { throw LedgerError.notFound }
            let sourceGUID = lookup.string(at: 0)

            let delete = try database.prepare("DELETE FROM transactions WHERE id = ?")
            try delete.bind(id, at: 1)
            _ = try delete.step()
            guard sqliteChanges() > 0 else { throw LedgerError.notFound }

            if let sourceGUID {
                let source = try database.prepare("""
                    DELETE FROM imported_messages
                    WHERE source_guid = ? AND NOT EXISTS(
                        SELECT 1 FROM transactions WHERE source_guid = ?
                    )
                """)
                try source.bind(sourceGUID, at: 1).bind(sourceGUID, at: 2)
                _ = try source.step()
            }
        }
    }

    func budgetConfiguration() throws -> BudgetConfiguration {
        let total = try database.prepare("SELECT monthly_total_minor FROM budget_settings WHERE id = 1")
        let monthlyTotal: Int64?
        if try total.step(), total.string(at: 0) != nil { monthlyTotal = total.int64(at: 0) }
        else { monthlyTotal = nil }

        let statement = try database.prepare("""
            SELECT cb.category_id, c.name, cb.monthly_limit_minor
            FROM category_budgets cb JOIN categories c ON c.id = cb.category_id
            ORDER BY c.name, cb.category_id
        """)
        var categories: [CategoryBudget] = []
        while try statement.step() {
            categories.append(.init(
                categoryID: statement.int64(at: 0),
                categoryName: statement.string(at: 1) ?? "",
                monthlyLimitMinor: statement.int64(at: 2)
            ))
        }
        return BudgetConfiguration(monthlyTotalMinor: monthlyTotal, categories: categories)
    }

    func replaceBudgets(monthlyTotalMinor: Int64?, categoryLimits: [CategoryBudgetInput]) throws {
        if let monthlyTotalMinor, monthlyTotalMinor <= 0 { throw LedgerError.invalidInput("总预算必须大于零") }
        let categoryIDs = categoryLimits.map(\.categoryID)
        guard Set(categoryIDs).count == categoryIDs.count else { throw LedgerError.invalidInput("分类预算不能重复") }
        guard categoryLimits.allSatisfy({ $0.monthlyLimitMinor > 0 }) else {
            throw LedgerError.invalidInput("分类预算必须大于零")
        }

        try database.inTransaction {
            for id in categoryIDs {
                let category = try database.prepare("SELECT 1 FROM categories WHERE id = ?")
                try category.bind(id, at: 1)
                guard try category.step() else { throw LedgerError.invalidInput("预算包含不存在的分类") }
            }
            let now = isoFormatter.string(from: Date())
            try database.execute("DELETE FROM category_budgets; DELETE FROM budget_settings;")
            if let monthlyTotalMinor {
                let total = try database.prepare("INSERT INTO budget_settings(id, monthly_total_minor, updated_at) VALUES(1, ?, ?)")
                try total.bind(monthlyTotalMinor, at: 1).bind(now, at: 2)
                _ = try total.step()
            }
            let category = try database.prepare("INSERT INTO category_budgets(category_id, monthly_limit_minor, updated_at) VALUES(?, ?, ?)")
            for item in categoryLimits {
                try category.bind(item.categoryID, at: 1)
                    .bind(item.monthlyLimitMinor, at: 2)
                    .bind(now, at: 3)
                _ = try category.step()
                category.reset()
            }
        }
    }

    func dashboard(for date: Date = Date()) throws -> DashboardSummary {
        let bounds = monthBounds(containing: date)
        let total = try spendingTotal(from: bounds.start, before: bounds.end)
        let budget = try budgetConfiguration()
        let budgetByCategory = Dictionary(uniqueKeysWithValues: budget.categories.map { ($0.categoryID, $0.monthlyLimitMinor) })

        let merchantGrouped = try database.prepare("""
            SELECT t.category_id, t.merchant_normalized, SUM(t.amount_minor), COUNT(*)
            FROM transactions t
            WHERE t.state = 'confirmed' AND t.kind = 'purchase' AND t.purchased_at >= ? AND t.purchased_at < ?
            GROUP BY t.category_id, t.merchant_normalized
            ORDER BY SUM(t.amount_minor) DESC, t.merchant_normalized ASC
        """)
        try merchantGrouped.bind(isoFormatter.string(from: bounds.start), at: 1)
            .bind(isoFormatter.string(from: bounds.end), at: 2)
        var merchantsByCategory: [Int64?: [MerchantTotal]] = [:]
        while try merchantGrouped.step() {
            let categoryID = merchantGrouped.string(at: 0) == nil ? nil : merchantGrouped.int64(at: 0)
            guard let merchant = merchantGrouped.string(at: 1) else { continue }
            merchantsByCategory[categoryID, default: []].append(.init(
                merchant: merchant,
                amountMinor: merchantGrouped.int64(at: 2),
                transactionCount: merchantGrouped.int(at: 3)
            ))
        }

        let grouped = try database.prepare("""
            SELECT t.category_id, COALESCE(c.name, '未分类'), SUM(t.amount_minor)
            FROM transactions t LEFT JOIN categories c ON c.id = t.category_id
            WHERE t.state = 'confirmed' AND t.kind = 'purchase' AND t.purchased_at >= ? AND t.purchased_at < ?
            GROUP BY t.category_id, COALESCE(c.name, '未分类')
        """)
        try grouped.bind(isoFormatter.string(from: bounds.start), at: 1)
            .bind(isoFormatter.string(from: bounds.end), at: 2)
        var byCategory: [CategoryTotal] = []
        var seenCategoryIDs = Set<Int64>()
        while try grouped.step() {
            let categoryID = grouped.string(at: 0) == nil ? nil : grouped.int64(at: 0)
            let amount = grouped.int64(at: 2)
            let limit = categoryID.flatMap { budgetByCategory[$0] }
            if let categoryID { seenCategoryIDs.insert(categoryID) }
            byCategory.append(.init(
                categoryID: categoryID,
                category: grouped.string(at: 1) ?? "未分类",
                amountMinor: amount,
                budgetMinor: limit,
                remainingMinor: limit.map { $0 - amount },
                merchants: merchantsByCategory[categoryID] ?? []
            ))
        }
        for item in budget.categories where !seenCategoryIDs.contains(item.categoryID) {
            byCategory.append(.init(
                categoryID: item.categoryID,
                category: item.categoryName,
                amountMinor: 0,
                budgetMinor: item.monthlyLimitMinor,
                remainingMinor: item.monthlyLimitMinor,
                merchants: []
            ))
        }
        byCategory.sort { lhs, rhs in
            lhs.amountMinor == rhs.amountMinor ? lhs.category < rhs.category : lhs.amountMinor > rhs.amountMinor
        }

        var trend: [MonthlyTrendPoint] = []
        for offset in stride(from: -5, through: 0, by: 1) {
            guard let monthDate = calendar.date(byAdding: .month, value: offset, to: bounds.start) else { continue }
            let monthBounds = monthBounds(containing: monthDate)
            let monthTotal = try spendingTotal(from: monthBounds.start, before: monthBounds.end)
            trend.append(.init(
                month: monthBounds.name,
                expenseMinor: monthTotal.amount,
                transactionCount: monthTotal.count,
                totalBudgetMinor: budget.monthlyTotalMinor
            ))
        }

        return DashboardSummary(
            month: bounds.name,
            availableMonths: try dashboardMonths(including: date),
            confirmedExpenseMinor: total.amount,
            pendingCount: try pendingCount(),
            transactionCount: total.count,
            totalBudgetMinor: budget.monthlyTotalMinor,
            remainingMinor: budget.monthlyTotalMinor.map { $0 - total.amount },
            byCategory: byCategory,
            trend: trend
        )
    }

    func exportBackup(appVersion: String = "1.0") throws -> Data {
        let backup = LedgerBackup(
            format: LedgerBackup.formatIdentifier,
            schemaVersion: LedgerBackup.currentSchemaVersion,
            appVersion: appVersion,
            exportedAt: Date(),
            payload: .init(
                metadata: .init(lastScannedRowID: try lastScannedRowIDLocked()),
                categories: try categories(),
                merchantRules: try merchantRuleBackups(),
                merchantAliases: try merchantAliasBackups(),
                importedMessages: try importedMessageBackups(),
                transactions: try allTransactions(),
                budgets: try budgetConfiguration()
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    /// Legacy transaction-only export retained for existing callers. New backup UI uses exportBackup().
    func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(try allTransactions())
    }

    func restoreBackup(from data: Data) throws {
        guard data.count <= Self.maximumBackupSize else { throw LedgerError.invalidInput("备份文件超过 50 MiB") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup: LedgerBackup
        do { backup = try decoder.decode(LedgerBackup.self, from: data) }
        catch { throw LedgerError.invalidInput("备份 JSON 格式无效：\(error.localizedDescription)") }
        try validate(backup)

        let nextRevision = (try datasetRevisionLocked()).addingReportingOverflow(1)
        guard !nextRevision.overflow else { throw LedgerError.database("数据集版本溢出") }
        try database.inTransaction {
            try database.execute("""
                DELETE FROM category_budgets;
                DELETE FROM budget_settings;
                DELETE FROM merchant_rules;
                DELETE FROM merchant_aliases;
                DELETE FROM transactions;
                DELETE FROM imported_messages;
                DELETE FROM categories;
                DELETE FROM metadata;
            """)
            try restoreCategories(backup.payload.categories)
            try restoreImportedMessages(backup.payload.importedMessages)
            try restoreTransactions(backup.payload.transactions)
            try restoreMerchantRules(backup.payload.merchantRules)
            try restoreMerchantAliases(backup.payload.merchantAliases ?? [])
            try restoreBudgets(backup.payload.budgets)
            try setMetadataValue(String(backup.payload.metadata.lastScannedRowID), for: "last_scanned_rowid")
            try setMetadataValue(String(nextRevision.partialValue), for: "dataset_revision")

            let foreignKeys = try database.prepare("PRAGMA foreign_key_check")
            guard try !foreignKeys.step() else { throw LedgerError.invalidInput("备份包含无效的关联关系") }
        }
    }

    func exportCSV() throws -> Data {
        var rows = ["id,date,merchant,amount,currency,category,note,source"]
        for item in try transactions(state: .confirmed, limit: 100_000) {
            let amount = String(format: "%lld.%02lld", item.amountMinor / 100, item.amountMinor % 100)
            rows.append([
                item.id,
                isoFormatter.string(from: item.purchasedAt),
                item.merchantNormalized,
                amount,
                item.currency,
                item.categoryName ?? "",
                item.note ?? "",
                item.sourceGUID == nil ? "manual" : "sms"
            ].map(Self.csvEscape).joined(separator: ","))
        }
        return Data((rows.joined(separator: "\n") + "\n").utf8)
    }

    private func lastScannedRowIDLocked() throws -> Int64 {
        try metadataInt64(for: "last_scanned_rowid") ?? 0
    }

    private func datasetRevisionLocked() throws -> Int64 {
        try metadataInt64(for: "dataset_revision") ?? 0
    }

    private func metadataInt64(for key: String) throws -> Int64? {
        let statement = try database.prepare("SELECT value FROM metadata WHERE key = ?")
        try statement.bind(key, at: 1)
        guard try statement.step(), let value = statement.string(at: 0) else { return nil }
        guard let parsed = Int64(value) else { throw LedgerError.database("元数据 \(key) 无效") }
        return parsed
    }

    private func setMetadataValue(_ value: String, for key: String) throws {
        let statement = try database.prepare("""
            INSERT INTO metadata(key, value) VALUES(?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """)
        try statement.bind(key, at: 1).bind(value, at: 2)
        _ = try statement.step()
    }

    private func transaction(id: String) throws -> LedgerTransaction {
        let statement = try database.prepare(Self.transactionSelect + " WHERE t.id = ?")
        try statement.bind(id, at: 1)
        guard try statement.step() else { throw LedgerError.notFound }
        return try decodeTransaction(statement)
    }

    private func allTransactions() throws -> [LedgerTransaction] {
        let statement = try database.prepare(Self.transactionSelect + " ORDER BY t.purchased_at DESC, t.id DESC")
        var result: [LedgerTransaction] = []
        while try statement.step() { result.append(try decodeTransaction(statement)) }
        return result
    }

    private func decodeTransaction(_ statement: SQLiteStatement) throws -> LedgerTransaction {
        guard let id = statement.string(at: 0),
              let stateRaw = statement.string(at: 2), let state = TransactionState(rawValue: stateRaw),
              let kindRaw = statement.string(at: 3), let kind = TransactionKind(rawValue: kindRaw),
              let dateText = statement.string(at: 6), let purchasedAt = isoFormatter.date(from: dateText),
              let merchantRaw = statement.string(at: 7), let merchantNormalized = statement.string(at: 8),
              let currency = statement.string(at: 10),
              let createdText = statement.string(at: 14), let createdAt = isoFormatter.date(from: createdText),
              let updatedText = statement.string(at: 15), let updatedAt = isoFormatter.date(from: updatedText)
        else { throw LedgerError.database("交易记录包含无效字段") }
        let categoryID = statement.string(at: 11) == nil ? nil : statement.int64(at: 11)
        return LedgerTransaction(
            id: id,
            sourceGUID: statement.string(at: 1),
            state: state,
            kind: kind,
            cardLast4: statement.string(at: 4),
            paymentMethod: statement.string(at: 5),
            purchasedAt: purchasedAt,
            merchantRaw: merchantRaw,
            merchantNormalized: merchantNormalized,
            amountMinor: statement.int64(at: 9),
            currency: currency,
            categoryID: categoryID,
            categoryName: statement.string(at: 12),
            note: statement.string(at: 13),
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func categoryForMerchant(key: String) throws -> Int64? {
        let statement = try database.prepare("SELECT category_id FROM merchant_rules WHERE merchant_key = ?")
        try statement.bind(key, at: 1)
        return try statement.step() ? statement.int64(at: 0) : nil
    }

    private func merchantDisplayName(for key: String) throws -> String? {
        let statement = try database.prepare("SELECT display_name FROM merchant_aliases WHERE merchant_key = ?")
        try statement.bind(key, at: 1)
        return try statement.step() ? statement.string(at: 0) : nil
    }

    /// Stores the friendly name against the bank's original merchant description
    /// and immediately applies it to all existing SMS transactions from that merchant.
    private func saveMerchantAlias(rawMerchant: String, displayName: String, updatedAt: String) throws {
        let cleanDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDisplayName.isEmpty else { throw LedgerError.invalidInput("商户不能为空") }
        let key = Self.merchantKey(rawMerchant)
        guard !key.isEmpty else { throw LedgerError.invalidInput("银行商户描述无效") }

        if cleanDisplayName == rawMerchant.trimmingCharacters(in: .whitespacesAndNewlines) {
            let delete = try database.prepare("DELETE FROM merchant_aliases WHERE merchant_key = ?")
            try delete.bind(key, at: 1)
            _ = try delete.step()
        } else {
            let alias = try database.prepare("""
                INSERT INTO merchant_aliases(merchant_key, display_name, updated_at) VALUES(?, ?, ?)
                ON CONFLICT(merchant_key) DO UPDATE SET display_name = excluded.display_name, updated_at = excluded.updated_at
            """)
            try alias.bind(key, at: 1).bind(cleanDisplayName, at: 2).bind(updatedAt, at: 3)
            _ = try alias.step()
        }

        let candidates = try database.prepare("SELECT id, merchant_raw FROM transactions WHERE source_guid IS NOT NULL")
        var matchingIDs: [String] = []
        while try candidates.step() {
            if let id = candidates.string(at: 0), let raw = candidates.string(at: 1), Self.merchantKey(raw) == key {
                matchingIDs.append(id)
            }
        }
        let update = try database.prepare("UPDATE transactions SET merchant_normalized = ?, updated_at = ? WHERE id = ?")
        for id in matchingIDs {
            try update.bind(cleanDisplayName, at: 1).bind(updatedAt, at: 2).bind(id, at: 3)
            _ = try update.step()
            update.reset()
        }
    }

    private func spendingTotal(from: Date, before: Date) throws -> (amount: Int64, count: Int) {
        let statement = try database.prepare("""
            SELECT COALESCE(SUM(amount_minor), 0), COUNT(*) FROM transactions
            WHERE state = 'confirmed' AND kind = 'purchase' AND purchased_at >= ? AND purchased_at < ?
        """)
        try statement.bind(isoFormatter.string(from: from), at: 1)
            .bind(isoFormatter.string(from: before), at: 2)
        _ = try statement.step()
        return (statement.int64(at: 0), statement.int(at: 1))
    }

    /// Returns every ledger month between the earliest and latest confirmed
    /// purchase, including empty months so the dashboard selector is continuous.
    private func dashboardMonths(including selectedDate: Date) throws -> [String] {
        let statement = try database.prepare("""
            SELECT MIN(purchased_at), MAX(purchased_at)
            FROM transactions
            WHERE state = 'confirmed' AND kind = 'purchase'
        """)
        _ = try statement.step()
        let selectedStart = monthBounds(containing: selectedDate).start
        let earliest = statement.string(at: 0).flatMap(isoFormatter.date)
        let latest = statement.string(at: 1).flatMap(isoFormatter.date)
        let first = min(selectedStart, earliest.map { monthBounds(containing: $0).start } ?? selectedStart)
        let last = max(selectedStart, latest.map { monthBounds(containing: $0).start } ?? selectedStart)

        var months: [String] = []
        var cursor = first
        while cursor <= last {
            months.append(monthBounds(containing: cursor).name)
            guard let next = calendar.date(byAdding: .month, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return months.reversed()
    }

    private func monthBounds(containing date: Date) -> (start: Date, end: Date, name: String) {
        let components = calendar.dateComponents([.year, .month], from: date)
        let start = calendar.date(from: components) ?? date
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? date
        return (start, end, String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0))
    }

    private func importedMessageBackups() throws -> [ImportedMessageBackup] {
        let statement = try database.prepare("""
            SELECT id, source_guid, source_rowid, sender, body_hash, dedupe_fingerprint,
                   raw_text, received_at, parse_status, error_text
            FROM imported_messages ORDER BY id
        """)
        var result: [ImportedMessageBackup] = []
        while try statement.step() {
            guard let sourceGUID = statement.string(at: 1),
                  let bodyHash = statement.string(at: 4),
                  let rawText = statement.string(at: 6),
                  let receivedText = statement.string(at: 7),
                  let receivedAt = isoFormatter.date(from: receivedText),
                  let parseStatus = statement.string(at: 8)
            else { throw LedgerError.database("导入消息包含无效字段") }
            result.append(.init(
                id: statement.int64(at: 0), sourceGUID: sourceGUID,
                sourceRowID: statement.int64(at: 2), sender: statement.string(at: 3),
                bodyHash: bodyHash, dedupeFingerprint: statement.string(at: 5), rawText: rawText,
                receivedAt: receivedAt, parseStatus: parseStatus, errorText: statement.string(at: 9)
            ))
        }
        return result
    }

    private func merchantRuleBackups() throws -> [MerchantRuleBackup] {
        let statement = try database.prepare("SELECT id, merchant_key, category_id FROM merchant_rules ORDER BY id")
        var result: [MerchantRuleBackup] = []
        while try statement.step() {
            guard let key = statement.string(at: 1) else { throw LedgerError.database("商户规则包含无效字段") }
            result.append(.init(id: statement.int64(at: 0), merchantKey: key, categoryID: statement.int64(at: 2)))
        }
        return result
    }

    private func merchantAliasBackups() throws -> [MerchantAliasBackup] {
        let statement = try database.prepare("SELECT merchant_key, display_name, updated_at FROM merchant_aliases ORDER BY merchant_key")
        var result: [MerchantAliasBackup] = []
        while try statement.step() {
            guard let key = statement.string(at: 0),
                  let displayName = statement.string(at: 1),
                  let updatedAtText = statement.string(at: 2),
                  let updatedAt = isoFormatter.date(from: updatedAtText)
            else { throw LedgerError.database("商户别名包含无效字段") }
            result.append(.init(merchantKey: key, displayName: displayName, updatedAt: updatedAt))
        }
        return result
    }

    private func validate(_ backup: LedgerBackup) throws {
        guard backup.format == LedgerBackup.formatIdentifier else { throw LedgerError.invalidInput("不是 EchoRecord 完整备份") }
        guard backup.schemaVersion == LedgerBackup.currentSchemaVersion else {
            throw LedgerError.unsupportedBackupVersion(backup.schemaVersion)
        }
        guard backup.payload.metadata.lastScannedRowID >= 0 else { throw LedgerError.invalidInput("备份扫描游标无效") }

        let categoryIDs = backup.payload.categories.map(\.id)
        let categoryNames = backup.payload.categories.map(\.name)
        guard Set(categoryIDs).count == categoryIDs.count, Set(categoryNames).count == categoryNames.count,
              backup.payload.categories.allSatisfy({ $0.id > 0 && !$0.name.isEmpty && !$0.color.isEmpty })
        else { throw LedgerError.invalidInput("备份分类无效或重复") }
        let categories = Set(categoryIDs)

        let sourceGUIDs = backup.payload.importedMessages.map(\.sourceGUID)
        let sourceRows = backup.payload.importedMessages.map(\.sourceRowID)
        let fingerprints = backup.payload.importedMessages.compactMap(\.dedupeFingerprint)
        guard Set(sourceGUIDs).count == sourceGUIDs.count,
              Set(sourceRows).count == sourceRows.count,
              Set(fingerprints).count == fingerprints.count,
              backup.payload.importedMessages.allSatisfy({
                  $0.id > 0 && !$0.sourceGUID.isEmpty && !$0.bodyHash.isEmpty && !$0.rawText.isEmpty
                      && ($0.parseStatus == "recognized" || $0.parseStatus == "unrecognized")
              })
        else { throw LedgerError.invalidInput("备份短信记录无效或重复") }
        let sources = Set(sourceGUIDs)

        let transactionIDs = backup.payload.transactions.map(\.id)
        let transactionSources = backup.payload.transactions.compactMap(\.sourceGUID)
        guard Set(transactionIDs).count == transactionIDs.count,
              Set(transactionSources).count == transactionSources.count,
              backup.payload.transactions.allSatisfy({ transaction in
                  !transaction.id.isEmpty && transaction.amountMinor >= 0 && transaction.currency == "AUD"
                      && transaction.categoryID.map(categories.contains) != false
                      && transaction.sourceGUID.map(sources.contains) != false
              })
        else { throw LedgerError.invalidInput("备份交易记录无效或关联缺失") }

        let ruleIDs = backup.payload.merchantRules.map(\.id)
        let ruleKeys = backup.payload.merchantRules.map(\.merchantKey)
        guard Set(ruleIDs).count == ruleIDs.count, Set(ruleKeys).count == ruleKeys.count,
              backup.payload.merchantRules.allSatisfy({ $0.id > 0 && !$0.merchantKey.isEmpty && categories.contains($0.categoryID) })
        else { throw LedgerError.invalidInput("备份商户规则无效或重复") }

        let aliases = backup.payload.merchantAliases ?? []
        let aliasKeys = aliases.map(\.merchantKey)
        guard Set(aliasKeys).count == aliasKeys.count,
              aliases.allSatisfy({ !$0.merchantKey.isEmpty && !$0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw LedgerError.invalidInput("备份商户别名无效或重复") }

        if let total = backup.payload.budgets.monthlyTotalMinor, total <= 0 { throw LedgerError.invalidInput("备份总预算无效") }
        let budgetIDs = backup.payload.budgets.categories.map(\.categoryID)
        guard Set(budgetIDs).count == budgetIDs.count,
              backup.payload.budgets.categories.allSatisfy({ categories.contains($0.categoryID) && $0.monthlyLimitMinor > 0 })
        else { throw LedgerError.invalidInput("备份分类预算无效或重复") }
    }

    private func restoreCategories(_ values: [LedgerCategory]) throws {
        let statement = try database.prepare("INSERT INTO categories(id, name, color) VALUES(?, ?, ?)")
        for value in values {
            try statement.bind(value.id, at: 1).bind(value.name, at: 2).bind(value.color, at: 3)
            _ = try statement.step(); statement.reset()
        }
    }

    private func restoreImportedMessages(_ values: [ImportedMessageBackup]) throws {
        let statement = try database.prepare("""
            INSERT INTO imported_messages(
                id, source_guid, source_rowid, sender, body_hash, dedupe_fingerprint,
                raw_text, received_at, parse_status, error_text
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        for value in values {
            try statement.bind(value.id, at: 1).bind(value.sourceGUID, at: 2)
                .bind(value.sourceRowID, at: 3).bind(value.sender, at: 4)
                .bind(value.bodyHash, at: 5).bind(value.dedupeFingerprint, at: 6)
                .bind(value.rawText, at: 7).bind(isoFormatter.string(from: value.receivedAt), at: 8)
                .bind(value.parseStatus, at: 9).bind(value.errorText, at: 10)
            _ = try statement.step(); statement.reset()
        }
    }

    private func restoreTransactions(_ values: [LedgerTransaction]) throws {
        let statement = try database.prepare("""
            INSERT INTO transactions(
                id, source_guid, state, kind, card_last4, payment_method, purchased_at,
                merchant_raw, merchant_normalized, amount_minor, currency, category_id,
                note, created_at, updated_at
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        for value in values {
            try statement.bind(value.id, at: 1).bind(value.sourceGUID, at: 2)
                .bind(value.state.rawValue, at: 3).bind(value.kind.rawValue, at: 4)
                .bind(value.cardLast4, at: 5).bind(value.paymentMethod, at: 6)
                .bind(isoFormatter.string(from: value.purchasedAt), at: 7)
                .bind(value.merchantRaw, at: 8).bind(value.merchantNormalized, at: 9)
                .bind(value.amountMinor, at: 10).bind(value.currency, at: 11)
                .bind(value.categoryID, at: 12).bind(value.note, at: 13)
                .bind(isoFormatter.string(from: value.createdAt), at: 14)
                .bind(isoFormatter.string(from: value.updatedAt), at: 15)
            _ = try statement.step(); statement.reset()
        }
    }

    private func restoreMerchantRules(_ values: [MerchantRuleBackup]) throws {
        let statement = try database.prepare("INSERT INTO merchant_rules(id, merchant_key, category_id) VALUES(?, ?, ?)")
        for value in values {
            try statement.bind(value.id, at: 1).bind(value.merchantKey, at: 2).bind(value.categoryID, at: 3)
            _ = try statement.step(); statement.reset()
        }
    }

    private func restoreMerchantAliases(_ values: [MerchantAliasBackup]) throws {
        let statement = try database.prepare("INSERT INTO merchant_aliases(merchant_key, display_name, updated_at) VALUES(?, ?, ?)")
        for value in values {
            try statement.bind(value.merchantKey, at: 1)
                .bind(value.displayName, at: 2)
                .bind(isoFormatter.string(from: value.updatedAt), at: 3)
            _ = try statement.step(); statement.reset()
        }
    }

    private func restoreBudgets(_ value: BudgetConfiguration) throws {
        let now = isoFormatter.string(from: Date())
        if let monthlyTotal = value.monthlyTotalMinor {
            let statement = try database.prepare("INSERT INTO budget_settings(id, monthly_total_minor, updated_at) VALUES(1, ?, ?)")
            try statement.bind(monthlyTotal, at: 1).bind(now, at: 2)
            _ = try statement.step()
        }
        let statement = try database.prepare("INSERT INTO category_budgets(category_id, monthly_limit_minor, updated_at) VALUES(?, ?, ?)")
        for item in value.categories {
            try statement.bind(item.categoryID, at: 1).bind(item.monthlyLimitMinor, at: 2).bind(now, at: 3)
            _ = try statement.step(); statement.reset()
        }
    }

    private func sqliteChanges() -> Int {
        let statement = try? database.prepare("SELECT changes()")
        guard let statement, (try? statement.step()) == true else { return 0 }
        return statement.int(at: 0)
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func messageFingerprint(sender: String?, bodyHash: String, receivedAt: Date) -> String {
        let exactTimestamp = String(receivedAt.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
        return sha256("\(sender ?? "")\u{0}\(bodyHash)\u{0}\(exactTimestamp)")
    }

    private static func merchantKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
            .lowercased()
    }

    private struct PageCursor: Codable {
        let purchasedAt: String
        let id: String
    }

    private static func encodePageCursor(_ transaction: LedgerTransaction) throws -> String {
        let formatter = ISO8601DateFormatter()
        let data = try JSONEncoder().encode(PageCursor(purchasedAt: formatter.string(from: transaction.purchasedAt), id: transaction.id))
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decodePageCursor(_ value: String) throws -> PageCursor {
        guard value.count <= 512 else { throw LedgerError.invalidInput("分页游标无效") }
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let formatter = ISO8601DateFormatter()
        guard let data = Data(base64Encoded: base64),
              let cursor = try? JSONDecoder().decode(PageCursor.self, from: data),
              let purchasedAt = formatter.date(from: cursor.purchasedAt),
              !cursor.id.isEmpty
        else { throw LedgerError.invalidInput("分页游标无效") }
        return PageCursor(purchasedAt: formatter.string(from: purchasedAt), id: cursor.id)
    }

    private static func csvEscape(_ value: String) -> String {
        let firstVisible = value.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" }).first
        let protected = firstVisible.map({ "=+-@".contains($0) }) == true ? "'\(value)" : value
        if protected.contains(",") || protected.contains("\"") || protected.contains("\n") || protected.contains("\r") {
            return "\"\(protected.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return protected
    }

    private static let transactionSelect = """
        SELECT t.id, t.source_guid, t.state, t.kind, t.card_last4, t.payment_method,
               t.purchased_at, t.merchant_raw, t.merchant_normalized, t.amount_minor,
               t.currency, t.category_id, c.name, t.note, t.created_at, t.updated_at
        FROM transactions t LEFT JOIN categories c ON c.id = t.category_id
    """
}
