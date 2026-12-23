import Foundation

enum MessagesReaderError: LocalizedError {
    case databaseMissing
    case permissionDenied
    case queryFailed(String)

    var errorDescription: String? {
        switch self {
        case .databaseMissing:
            return "未找到 Messages 数据库。请先在 Mac 的“信息”中登录并启用短信转发。"
        case .permissionDenied:
            return "无法读取 Messages 数据库。请在“系统设置 → 隐私与安全性 → 完全磁盘访问”中允许 EchoRecord。"
        case .queryFailed(let message):
            return "读取 Messages 数据库失败：\(message)"
        }
    }
}

actor MessagesDatabaseReader {
    private let databaseURL: URL

    init(databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Messages/chat.db")) {
        self.databaseURL = databaseURL
    }

    /// Opens Apple's database read-only for every batch. No method in this type executes
    /// INSERT, UPDATE, DELETE, PRAGMA writes, or opens the database with write flags.
    func messages(after rowID: Int64, limit: Int = 500) throws -> [SourceMessage] {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            throw MessagesReaderError.databaseMissing
        }
        guard FileManager.default.isReadableFile(atPath: databaseURL.path) else {
            throw MessagesReaderError.permissionDenied
        }

        do {
            let database = try SQLiteConnection(url: databaseURL, readOnly: true)
            let statement = try database.prepare("""
                SELECT m.ROWID,
                       m.guid,
                       m.text,
                       m.attributedBody, m.date, h.id
                FROM message m
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE m.ROWID > ? AND COALESCE(m.is_from_me, 0) = 0
                ORDER BY m.ROWID ASC
                LIMIT ?
            """)
            try statement.bind(rowID, at: 1).bind(limit, at: 2)
            var result: [SourceMessage] = []
            while try statement.step() {
                let rowID = statement.int64(at: 0)
                let guid = statement.string(at: 1).flatMap(Self.nonBlankValue)
                let plainText = statement.string(at: 2)
                let text = Self.nonBlankValue(plainText)
                    ?? Self.decodeAttributedBody(statement.data(at: 3))
                    ?? ""
                result.append(SourceMessage(
                    rowID: rowID,
                    guid: guid,
                    sender: statement.string(at: 5),
                    text: text,
                    receivedAt: Self.appleMessageDate(statement.int64(at: 4))
                ))
            }
            return result
        } catch let error as MessagesReaderError {
            throw error
        } catch let error as LedgerError {
            let description = error.localizedDescription.lowercased()
            if description.contains("not authorized") || description.contains("permission") || description.contains("readonly") {
                throw MessagesReaderError.permissionDenied
            }
            throw MessagesReaderError.queryFailed(error.localizedDescription)
        } catch {
            throw MessagesReaderError.queryFailed(error.localizedDescription)
        }
    }

    private static func appleMessageDate(_ raw: Int64) -> Date {
        let value = Double(raw)
        let seconds = abs(value) > 10_000_000_000 ? value / 1_000_000_000 : value
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    private static func nonBlankValue(_ value: String?) -> String? {
        guard let value,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return value
    }

    private static func decodeAttributedBody(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        if let attributed = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: data) {
            return attributed.string
        }
        let utf8 = String(decoding: data, as: UTF8.self)
        if let message = extractBankMessage(from: utf8) {
            return message
        }
        if let utf16 = String(data: data, encoding: .utf16LittleEndian), let message = extractBankMessage(from: utf16) {
            return message
        }
        return nil
    }

    private static func extractBankMessage(from value: String) -> String? {
        guard let start = value.range(of: "您的信用卡")?.lowerBound,
              let endRange = value.range(of: "【中国银行】", range: start..<value.endIndex)
        else { return nil }
        let scalars = value[start..<endRange.upperBound].unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
