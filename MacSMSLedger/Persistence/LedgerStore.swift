import CryptoKit
import Foundation

actor LedgerStore {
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
    }

    private static func migrate(_ database: SQLiteConnection) throws {
        try database.execute("PRAGMA journal_mode=WAL")
        try database.execute("PRAGMA foreign_keys=ON")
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
        CREATE INDEX IF NOT EXISTS idx_transactions_state_date ON transactions(state, purchased_at DESC);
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
    }

    func lastScannedRowID() throws -> Int64 {
        let statement = try database.prepare("SELECT value FROM metadata WHERE key = 'last_scanned_rowid'")
        guard try statement.step(), let value = statement.string(at: 0) else { return 0 }
        return Int64(value) ?? 0
    }

    func setLastScannedRowID(_ rowID: Int64) throws {
        let statement = try database.prepare("""
            INSERT INTO metadata(key, value) VALUES('last_scanned_rowid', ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """)
        try statement.bind(String(rowID), at: 1)
        _ = try statement.step()
    }

    func importMessage(_ message: SourceMessage) throws -> ImportResult {
        let exists = try database.prepare("SELECT 1 FROM imported_messages WHERE source_guid = ? OR source_rowid = ? LIMIT 1")
        try exists.bind(message.guid, at: 1).bind(message.rowID, at: 2)
        if try exists.step() { return ImportResult(wasNew: false, parsed: false) }

        let parsed = parser.parse(message.text)
        let bodyHash = SHA256.hash(data: Data(message.text.utf8)).map { String(format: "%02x", $0) }.joined()
        try database.inTransaction {
            let imported = try database.prepare("""
                INSERT INTO imported_messages(
                    source_guid, source_rowid, sender, body_hash, raw_text, received_at, parse_status, error_text
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
            """)
            try imported.bind(message.guid, at: 1)
                .bind(message.rowID, at: 2)
                .bind(message.sender, at: 3)
                .bind(bodyHash, at: 4)
                .bind(message.text, at: 5)
                .bind(isoFormatter.string(from: message.receivedAt), at: 6)
                .bind(parsed == nil ? "unrecognized" : "recognized", at: 7)
                .bind(parsed == nil ? "不符合当前中国银行消费短信格式" : nil, at: 8)
            _ = try imported.step()

            if let parsed {
                let merchantKey = Self.merchantKey(parsed.merchantRaw)
                let categoryID = try categoryForMerchant(key: merchantKey)
                let now = isoFormatter.string(from: Date())
                let transaction = try database.prepare("""
                    INSERT INTO transactions(
                        id, source_guid, state, kind, card_last4, payment_method, purchased_at,
                        merchant_raw, merchant_normalized, amount_minor, currency, category_id,
                        note, created_at, updated_at
                    ) VALUES(?, ?, 'pending', 'purchase', ?, ?, ?, ?, ?, ?, 'AUD', ?, NULL, ?, ?)
                """)
                try transaction.bind(UUID().uuidString, at: 1)
                    .bind(message.guid, at: 2)
                    .bind(parsed.cardLast4, at: 3)
                    .bind(parsed.paymentMethod, at: 4)
                    .bind(isoFormatter.string(from: parsed.purchasedAt), at: 5)
                    .bind(parsed.merchantRaw, at: 6)
                    .bind(parsed.merchantRaw, at: 7)
                    .bind(parsed.amountMinor, at: 8)
                    .bind(categoryID, at: 9)
                    .bind(now, at: 10)
                    .bind(now, at: 11)
                _ = try transaction.step()
            }
        }
        return ImportResult(wasNew: true, parsed: parsed != nil)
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
            result.append(.init(id: statement.int64(at: 0), name: statement.string(at: 1) ?? "", color: statement.string(at: 2) ?? "#64748B"))
        }
        return result
    }

    func transactions(state: TransactionState? = nil, limit: Int = 500) throws -> [LedgerTransaction] {
        let sql = Self.transactionSelect + (state == nil ? " ORDER BY t.purchased_at DESC LIMIT ?" : " WHERE t.state = ? ORDER BY t.purchased_at DESC LIMIT ?")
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

    func confirm(id: String, categoryID: Int64?, merchantNormalized: String?, createRule: Bool) throws {
        let current = try transaction(id: id)
        guard current.state == .pending else { throw LedgerError.invalidState }
        let normalized = merchantNormalized?.trimmingCharacters(in: .whitespacesAndNewlines)
        let merchant = (normalized?.isEmpty == false ? normalized! : current.merchantRaw)
        let now = isoFormatter.string(from: Date())
        try database.inTransaction {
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

    func updateTransaction(id: String, merchant: String, amountMinor: Int64, purchasedAt: Date, categoryID: Int64?, note: String?) throws {
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMerchant.isEmpty, amountMinor > 0 else { throw LedgerError.invalidInput("商户和金额无效") }
        let statement = try database.prepare("""
            UPDATE transactions SET merchant_normalized = ?, amount_minor = ?, purchased_at = ?, category_id = ?, note = ?, updated_at = ?
            WHERE id = ? AND state = 'confirmed'
        """)
        try statement.bind(cleanMerchant, at: 1)
            .bind(amountMinor, at: 2)
            .bind(isoFormatter.string(from: purchasedAt), at: 3)
            .bind(categoryID, at: 4)
            .bind(note, at: 5)
            .bind(isoFormatter.string(from: Date()), at: 6)
            .bind(id, at: 7)
        _ = try statement.step()
        guard sqliteChanges() > 0 else { throw LedgerError.notFound }
    }

    func deleteTransaction(id: String) throws {
        let statement = try database.prepare("DELETE FROM transactions WHERE id = ?")
        try statement.bind(id, at: 1)
        _ = try statement.step()
        guard sqliteChanges() > 0 else { throw LedgerError.notFound }
    }

    func dashboard(for date: Date = Date()) throws -> DashboardSummary {
        let components = calendar.dateComponents([.year, .month], from: date)
        let start = calendar.date(from: components) ?? date
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? date
        let startText = isoFormatter.string(from: start)
        let endText = isoFormatter.string(from: end)
        let month = String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)

        let total = try database.prepare("""
            SELECT COALESCE(SUM(amount_minor), 0), COUNT(*) FROM transactions
            WHERE state = 'confirmed' AND kind = 'purchase' AND purchased_at >= ? AND purchased_at < ?
        """)
        try total.bind(startText, at: 1).bind(endText, at: 2)
        _ = try total.step()

        let grouped = try database.prepare("""
            SELECT COALESCE(c.name, '未分类'), SUM(t.amount_minor) FROM transactions t
            LEFT JOIN categories c ON c.id = t.category_id
            WHERE t.state = 'confirmed' AND t.kind = 'purchase' AND t.purchased_at >= ? AND t.purchased_at < ?
            GROUP BY COALESCE(c.name, '未分类') ORDER BY SUM(t.amount_minor) DESC
        """)
        try grouped.bind(startText, at: 1).bind(endText, at: 2)
        var byCategory: [CategoryTotal] = []
        while try grouped.step() {
            byCategory.append(.init(category: grouped.string(at: 0) ?? "未分类", amountMinor: grouped.int64(at: 1)))
        }
        return DashboardSummary(
            month: month,
            confirmedExpenseMinor: total.int64(at: 0),
            pendingCount: try pendingCount(),
            transactionCount: total.int(at: 1),
            byCategory: byCategory
        )
    }

    func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(try transactions(limit: 100_000))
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

    private func transaction(id: String) throws -> LedgerTransaction {
        let statement = try database.prepare(Self.transactionSelect + " WHERE t.id = ?")
        try statement.bind(id, at: 1)
        guard try statement.step() else { throw LedgerError.notFound }
        return try decodeTransaction(statement)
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

    private func sqliteChanges() -> Int {
        let statement = try? database.prepare("SELECT changes()")
        guard let statement, (try? statement.step()) == true else { return 0 }
        return statement.int(at: 0)
    }

    private static func merchantKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
            .lowercased()
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }

    private static let transactionSelect = """
        SELECT t.id, t.source_guid, t.state, t.kind, t.card_last4, t.payment_method,
               t.purchased_at, t.merchant_raw, t.merchant_normalized, t.amount_minor,
               t.currency, t.category_id, c.name, t.note, t.created_at, t.updated_at
        FROM transactions t LEFT JOIN categories c ON c.id = t.category_id
    """
}
