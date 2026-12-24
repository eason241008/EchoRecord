import Combine
import Foundation

#if os(macOS)
    @testable import MacSMSLedger
#endif

private struct DeviceLedger: Codable {
    var ledgerID: String?
    var address = ""
    var lastSync: Date?
    var snapshot = MobileSnapshot(categories: [], confirmed: [], pending: [])
    var queue = [ManualEntry]()
}

@MainActor
final class MobileStore: ObservableObject {
    @Published private var ledger = DeviceLedger()
    @Published private(set) var isSyncing = false
    @Published private(set) var isConnected = false
    @Published var errorMessage: String?
    private let file: URL
    private let makeRemote: @MainActor (String) throws -> LedgerRemote
    private var remote: LedgerRemote?
    private var readFailed = false
    private var syncAgain = false

    var address: String { ledger.address }
    var lastSync: Date? { ledger.lastSync }
    var categories: [LedgerCategory] { ledger.snapshot.categories }
    var pending: [LedgerTransaction] { ledger.snapshot.pending }
    var queuedIDs: Set<String> { Set(ledger.queue.map(\.id)) }
    var confirmed: [LedgerTransaction] {
        guard !ledger.queue.isEmpty else { return ledger.snapshot.confirmed }
        let manual = ledger.queue.map { $0.transaction(categories: categories) }
        return (manual + ledger.snapshot.confirmed).sorted { $0.purchasedAt > $1.purchasedAt }
    }

    init(
        file: URL = URL.applicationSupportDirectory.appendingPathComponent("EchoRecord/ledger.json"),
        makeRemote: @escaping @MainActor (String) throws -> LedgerRemote = { try LedgerClient(address: $0) }
    ) {
        self.file = file
        self.makeRemote = makeRemote
        do {
            ledger = try JSONDecoder().decode(DeviceLedger.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            // A new installation starts with a usable local ledger.
        } catch {
            readFailed = true
            errorMessage = "无法读取本机账本。请解锁设备并重新打开，原文件已保留。"
        }
    }

    // Commit cache and outbox together. Never acknowledge an entry only in memory.
    private func save(_ next: DeviceLedger) throws {
        guard !readFailed else { throw LedgerError.invalidInput("本机账本无法读取，已停止写入。") }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
            if folder.lastPathComponent == "EchoRecord" {
                var directory = folder
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
            }
            let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
            let options: Data.WritingOptions = [.atomic]
        #endif
        try JSONEncoder().encode(next).write(to: file, options: options)
        ledger = next
    }

    func add(merchant: String, amountMinor: Int64, date: Date, categoryID: Int64?, note: String?) throws {
        let name = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let memo = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, name.count <= 120, !name.utf8.contains(0),
            memo.count <= 300, !memo.utf8.contains(0)
        else {
            throw LedgerError.invalidInput("请输入有效商户（最多 120 字）及备注（最多 300 字）。")
        }
        guard (1...99_999_999_999).contains(amountMinor) else { throw LedgerError.invalidInput("请输入有效金额。") }
        if let categoryID, !categories.contains(where: { $0.id == categoryID }) {
            throw LedgerError.invalidInput("分类已变化，请重新选择。")
        }
        var next = ledger
        next.queue.insert(
            ManualEntry(
                id: UUID().uuidString, merchant: name, amountMinor: amountMinor,
                purchasedDate: LedgerClock.day(date), categoryID: categoryID,
                note: memo.isEmpty ? nil : memo), at: 0)
        try save(next)
        if isSyncing { syncAgain = true } else if remote != nil { Task { await sync() } }
    }

    func discardQueued(id: String) throws {
        guard !isSyncing else { throw LedgerError.invalidInput("同步进行中，请稍后重试。") }
        var next = ledger
        next.queue.removeAll { $0.id == id }
        try save(next)
    }

    func connect(address: String, pin: String) async -> Bool {
        guard !isSyncing, !readFailed else { return false }
        isSyncing = true
        defer { finish() }
        do {
            let client = try makeRemote(address)
            try await client.login(pin: pin)
            let id = try await client.info()
            if let existing = ledger.ledgerID, existing != id {
                await client.logout()
                throw LedgerError.invalidInput("这不是上次连接的账本。请核对 Mac，切换账本前需先处理待同步流水并断开连接。")
            }
            // Bind even offline-first entries before the first POST, including when its reply is lost.
            var bound = ledger
            bound.ledgerID = id
            bound.address = client.address
            try save(bound)
            let previous = remote
            remote = client
            if let previous, previous !== client { await previous.logout() }
            try await exchange(client, id: id)
            return true
        } catch {
            report(error)
            return false
        }
    }

    func sync() async {
        guard !isSyncing else { return }
        guard let remote else {
            if !readFailed { errorMessage = "请连接 Mac 并输入 PIN，本机记录会保留。" }
            return
        }
        isSyncing = true
        defer { finish() }
        do {
            let id = try await remote.info()
            try await exchange(remote, id: id)
        } catch { report(error) }
    }

    func refreshIfPaired() async {
        if remote != nil { await sync() }
    }

    private func exchange(_ client: LedgerRemote, id: String) async throws {
        guard id == ledger.ledgerID else { throw LedgerError.invalidInput("Mac 账本已更换，请重新连接。") }
        let sending = ledger.queue
        for entry in sending.reversed() {
            try await client.upload(entry, ledgerID: id)
        }
        let snapshot = try await client.snapshot()
        guard try await client.info() == id else { throw LedgerError.invalidInput("账本在同步时发生变化，请重新连接。") }
        let sent = Set(sending.map(\.id))
        var next = ledger
        next.snapshot = snapshot
        next.queue.removeAll { sent.contains($0.id) }
        next.lastSync = Date()
        try save(next)
        isConnected = true
        errorMessage = nil
    }

    private func finish() {
        isSyncing = false
        if syncAgain {
            syncAgain = false
            if isConnected { Task { await sync() } }
        }
    }

    private func report(_ error: Error) {
        if case LedgerClientError.sessionExpired = error { remote = nil }
        isConnected = false
        errorMessage = error is URLError ? "暂时无法连接 Mac。请检查同一局域网和本地网络权限，离线记录已保留。" : error.localizedDescription
    }

    func disconnect() async {
        guard !isSyncing, !readFailed else { return }
        guard ledger.queue.isEmpty else {
            errorMessage = "还有待同步流水，断开前请先同步或处理这些记录。"
            return
        }
        isSyncing = true
        defer { finish() }
        do {
            let previous = remote
            try save(DeviceLedger())
            remote = nil
            isConnected = false
            errorMessage = nil
            await previous?.logout()
        } catch { report(error) }
    }

    func confirm(_ item: LedgerTransaction, merchant: String, categoryID: Int64?) async -> Bool {
        await changePending { try await $0.confirm(id: item.id, merchant: merchant, categoryID: categoryID) }
    }

    func ignore(_ item: LedgerTransaction) async -> Bool {
        await changePending { try await $0.ignore(id: item.id) }
    }

    private func changePending(_ action: (LedgerRemote) async throws -> Void) async -> Bool {
        guard let remote, isConnected, !isSyncing else { return false }
        isSyncing = true
        defer { finish() }
        do {
            let id = try await remote.info()
            guard id == ledger.ledgerID else { throw LedgerError.invalidInput("账本已变更，请重新连接。") }
            try await action(remote)
            try await exchange(remote, id: id)
            return true
        } catch {
            report(error)
            return false
        }
    }
}
