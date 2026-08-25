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
        try Task.checkCancellation()
        let recovered = try await store.reprocessUnrecognizedMessages()
        let checkpoint = try await store.scanCheckpoint()
        var cursor = checkpoint.cursor
        var scanned = 0
        var imported = 0
        var recognized = recovered

        while true {
            try Task.checkCancellation()
            let batch = try await reader.messages(after: cursor, limit: 500)
            guard !batch.isEmpty else { break }

            try Task.checkCancellation()
            let batchCursor = batch.reduce(cursor) { max($0, $1.rowID) }
            let candidates = batch.filter(Self.isBankCandidate)
            do {
                let result = try await store.importBatch(
                    candidates,
                    advancingCursorTo: batchCursor,
                    expectedRevision: checkpoint.revision
                )
                scanned += batch.count
                imported += result.imported
                recognized += result.recognized
                cursor = result.lastScannedRowID
            } catch LedgerError.staleDataset {
                // A recovery/reset installed a new dataset while this batch was
                // in flight. Leave the replacement checkpoint untouched; the
                // next scheduled scan will start from its revision.
                break
            }
            if batch.count < 500 { break }
        }
        return .init(scanned: scanned, imported: imported, recognized: recognized, highestRowID: cursor)
    }

    static func isBankCandidate(_ message: SourceMessage) -> Bool {
        let senderIsAllowed = message.sender.map(isAllowedBankSender) ?? false
        return senderIsAllowed
            || message.text.contains("【中国银行】")
            || message.text.contains("您的信用卡")
    }

    private static func isAllowedBankSender(_ sender: String) -> Bool {
        let digitScalars = sender.unicodeScalars.filter {
            CharacterSet.decimalDigits.contains($0)
        }
        let digits = String(String.UnicodeScalarView(digitScalars))
        return digits == "95566" || digits == "8695566"
    }
}
