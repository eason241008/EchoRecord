import Foundation

struct ScanOutcome: Sendable {
    let scanned: Int
    let imported: Int
    let recognized: Int
    let highestRowID: Int64
}

actor MessageScanner {
    private let reader: MessagesDatabaseReader
    private let store: LedgerStore

    init(reader: MessagesDatabaseReader, store: LedgerStore) {
        self.reader = reader
        self.store = store
    }

    func scanOnce() async throws -> ScanOutcome {
        var cursor = try await store.lastScannedRowID()
        var scanned = 0
        var imported = 0
        var recognized = 0

        while true {
            let batch = try await reader.messages(after: cursor, limit: 500)
            guard !batch.isEmpty else { break }
            for message in batch {
                scanned += 1
                if Self.isBankCandidate(message) {
                    let result = try await store.importMessage(message)
                    if result.wasNew { imported += 1 }
                    if result.parsed { recognized += 1 }
                }
                cursor = max(cursor, message.rowID)
                try await store.setLastScannedRowID(cursor)
            }
            if batch.count < 500 { break }
        }
        return .init(scanned: scanned, imported: imported, recognized: recognized, highestRowID: cursor)
    }

    private static func isBankCandidate(_ message: SourceMessage) -> Bool {
        message.text.contains("【中国银行】") || message.text.contains("您的信用卡")
    }
}
