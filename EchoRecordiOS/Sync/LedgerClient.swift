import Foundation

#if os(macOS)
    @testable import MacSMSLedger
#endif

enum LedgerClientError: LocalizedError {
    case sessionExpired
    case failure(String)

    var errorDescription: String? {
        switch self {
        case .sessionExpired: return "请重新输入 Mac 菜单栏中的 PIN 以继续同步。"
        case .failure(let message): return message
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
final class LedgerClient: LedgerRemote {
    private let base: URL
    private let session: URLSession
    var address: String { base.absoluteString }

    convenience init(address: String) throws {
        var host = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("http://") { host.removeFirst(7) }
        if host.hasSuffix("/") { host.removeLast() }
        if host.hasSuffix(":8787") { host.removeLast(5) }
        guard Self.isLocalHost(host), let url = URL(string: "http://\(host):8787") else {
            throw LedgerClientError.failure("请粘贴 Mac 的账本地址，或输入局域网 IP 或 .local 主机名。端口为 8787。")
        }
        self.init(base: url)
    }

    #if DEBUG
        convenience init(testingPort: Int, protocolClasses: [AnyClass]? = nil) throws {
            guard (1...65535).contains(testingPort), let url = URL(string: "http://127.0.0.1:\(testingPort)") else {
                throw LedgerClientError.failure("测试端口无效")
            }
            self.init(base: url, protocolClasses: protocolClasses)
        }
    #endif

    private init(base: URL, protocolClasses: [AnyClass]? = nil) {
        self.base = base
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 30
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private static func isLocalHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if host.hasSuffix(".local") {
            return host.utf8.count <= 253
                && labels.allSatisfy { label in
                    (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                        && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
                }
        }
        guard labels.count == 4 else { return false }
        let octets = labels.compactMap { UInt8($0) }
        guard octets.map(String.init).joined(separator: ".") == host else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
    }

    func login(pin: String) async throws {
        guard pin.utf8.count == 6, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LedgerClientError.failure("请输入 6 位数字 PIN。")
        }
        let _: APIMessage = try await request("login", body: JSONEncoder().encode(LoginRequest(pin: pin)))
    }

    func logout() async {
        let _: APIMessage? = try? await request("logout", body: Data())
        session.invalidateAndCancel()
    }

    func info() async throws -> String {
        let info: MobileLedgerInfo = try await request("mobile/info")
        guard info.version == 1 else { throw LedgerClientError.failure("同步版本不兼容，请更新两端的 EchoRecord。") }
        return info.ledgerID.uuidString
    }

    func upload(_ entry: ManualEntry, ledgerID: String) async throws {
        guard let ledger = UUID(uuidString: ledgerID), let id = UUID(uuidString: entry.id) else {
            throw LedgerClientError.failure("账本或交易编号无效。")
        }
        let payload = MobileManualRequest(
            ledgerID: ledger, id: id, merchant: entry.merchant, amountMinor: entry.amountMinor,
            purchasedDate: entry.purchasedDate, categoryID: entry.categoryID, note: entry.note
        )
        let created: CreateResponse = try await request("mobile/manual", body: JSONEncoder().encode(payload))
        guard UUID(uuidString: created.id) == id else { throw LedgerClientError.failure("Mac 返回的交易编号不一致。") }
    }

    func confirm(id: String, merchant: String, categoryID: Int64?) async throws {
        let body = ConfirmTransactionRequest(
            categoryID: categoryID, merchantNormalized: merchant, createRule: false, rememberMerchant: false
        )
        try await update(id: id, action: "confirm", body: JSONEncoder().encode(body))
    }

    func ignore(id: String) async throws {
        try await update(id: id, action: "ignore", body: Data())
    }

    private func update(id: String, action: String, body: Data) async throws {
        guard UUID(uuidString: id) != nil else { throw LedgerClientError.failure("交易编号无效。") }
        let _: APIMessage = try await request("transactions/\(id)/\(action)", body: body)
    }

    func snapshot() async throws -> MobileSnapshot {
        let categories: [LedgerCategory] = try await request("categories")
        let pending = try await transactions(.pending)
        let confirmed = try await transactions(.confirmed)
        // A transaction may have been confirmed on the Mac between these two requests.
        let ids = Set(confirmed.map(\.id))
        return MobileSnapshot(
            categories: categories, confirmed: confirmed, pending: pending.filter { !ids.contains($0.id) })
    }

    private func transactions(_ state: TransactionState) async throws -> [LedgerTransaction] {
        var entries: [LedgerTransaction] = []
        var ids = Set<String>()
        var cursors = Set<String>()
        let limit = URLQueryItem(name: "limit", value: "200")
        var query = [limit]
        while true {
            try Task.checkCancellation()
            let page: TransactionPage = try await request(state == .pending ? "pending" : "transactions", query: query)
            guard page.items.allSatisfy({ $0.state == state }) else {
                throw LedgerClientError.failure("Mac 返回的交易状态不一致，请重新同步。")
            }
            entries.append(contentsOf: page.items.filter { ids.insert($0.id).inserted })
            guard let next = page.nextCursor else { return entries }
            guard !page.items.isEmpty, (1...512).contains(next.utf8.count), cursors.insert(next).inserted else {
                throw LedgerClientError.failure("Mac 返回的分页信息无效，请重新同步。")
            }
            query = [limit, URLQueryItem(name: "cursor", value: next)]
        }
    }

    private func request<T: Decodable>(
        _ path: String, query: [URLQueryItem] = [], body: Data? = nil
    ) async throws -> T {
        var url = base.appendingPathComponent("api/" + path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.mainDocumentURL = base
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        switch response.statusCode {
        case 200...299:
            do { return try decoder.decode(T.self, from: data) } catch {
                throw LedgerClientError.failure("无法读取账本数据，请检查 Mac 地址和应用版本。")
            }
        case 401 where path != "login":
            throw LedgerClientError.sessionExpired
        case 404 where path.hasPrefix("mobile/"):
            throw LedgerClientError.failure("请先更新 Mac 版 EchoRecord，再连接手机。")
        default:
            let detail = try? decoder.decode(APIMessage.self, from: data)
            throw LedgerClientError.failure(detail?.message ?? "Mac 请求失败（\(response.statusCode)）。")
        }
    }
}
