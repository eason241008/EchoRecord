import Foundation
import Hummingbird
import HTTPTypes

enum WebServerState: Equatable, Sendable {
    case stopped
    case starting(host: String, port: Int)
    case running(host: String, port: Int)
    case failed(String)
}

private actor WebServerStartupSignal {
    private var result: Result<Void, Error>?
    private var continuations: [CheckedContinuation<Result<Void, Error>, Never>] = []

    func wait() async -> Result<Void, Error> {
        if let result { return result }
        return await withCheckedContinuation { continuations.append($0) }
    }

    func resolve(_ newResult: Result<Void, Error>) {
        guard result == nil else { return }
        result = newResult
        continuations.forEach { $0.resume(returning: newResult) }
        continuations.removeAll()
    }
}

private struct WebServerStartupError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

actor WebServerController {
    private static let maximumBackupSize = 50 * 1024 * 1024

    private let store: LedgerStore
    private let authentication: AuthenticationService
    private var serverTask: Task<Void, Never>?
    private var generation = 0
    private(set) var state: WebServerState = .stopped

    init(store: LedgerStore, authentication: AuthenticationService) {
        self.store = store
        self.authentication = authentication
    }

    /// Starts the listener and returns only after Hummingbird confirms the
    /// socket is bound, or after startup fails. A failed address can be retried.
    @discardableResult
    func start(host: String, port: Int = 8787) async -> WebServerState {
        if case .running(let currentHost, let currentPort) = state,
           currentHost == host, currentPort == port {
            return state
        }

        generation += 1
        let currentGeneration = generation
        if let serverTask {
            serverTask.cancel()
            await serverTask.value
        }
        self.serverTask = nil
        state = .starting(host: host, port: port)

        let signal = WebServerStartupSignal()
        let router = Self.buildRouter(store: store, authentication: authentication)
        let application = Application(
            router: router,
            configuration: .init(address: .hostname(host, port: port)),
            onServerRunning: { _ in await signal.resolve(.success(())) }
        )

        serverTask = Task { [weak self] in
            do {
                try await application.runService()
                let error = WebServerStartupError(message: "网页服务意外停止")
                await signal.resolve(.failure(error))
                await self?.serverExited(generation: currentGeneration, error: error)
            } catch is CancellationError {
                let error = CancellationError()
                await signal.resolve(.failure(error))
                await self?.serverExited(generation: currentGeneration, error: nil)
            } catch {
                await signal.resolve(.failure(error))
                await self?.serverExited(generation: currentGeneration, error: error)
            }
        }

        switch await signal.wait() {
        case .success where generation == currentGeneration:
            state = .running(host: host, port: port)
        case .failure(let error) where generation == currentGeneration:
            serverTask = nil
            if error is CancellationError {
                state = .stopped
            } else {
                state = .failed("无法启动网页服务：\(error.localizedDescription)")
            }
        default:
            break
        }
        return state
    }

    func stop() async {
        generation += 1
        let task = serverTask
        serverTask = nil
        state = .stopped
        task?.cancel()
        await task?.value
    }

    private func serverExited(generation exitedGeneration: Int, error: Error?) {
        guard generation == exitedGeneration else { return }
        serverTask = nil
        if let error {
            state = .failed("网页服务已停止：\(error.localizedDescription)")
            NSLog("MacSMSLedger web server stopped: %@", error.localizedDescription)
        } else {
            state = .stopped
        }
    }

    /// Internal so the app's test target can exercise the complete HTTP API
    /// without binding a port or starting the real application lifecycle.
    static func buildRouter(
        store: LedgerStore,
        authentication: AuthenticationService
    ) -> Router<BasicRequestContext> {
        let router = Router()

        router.get("/") { _, _ -> Response in
            resourceResponse(name: "index", extension: "html", contentType: "text/html; charset=utf-8")
        }
        router.get("/styles.css") { _, _ -> Response in
            resourceResponse(name: "styles", extension: "css", contentType: "text/css; charset=utf-8")
        }
        router.get("/app.js") { _, _ -> Response in
            resourceResponse(name: "app", extension: "js", contentType: "text/javascript; charset=utf-8")
        }

        router.get("/pair") { request, _ -> Response in
            guard let token = request.uri.queryParameters.get("t") else {
                return errorResponse("缺少配对令牌", status: .badRequest)
            }
            do {
                let session = try await authentication.pair(token: String(token))
                return redirectResponse(to: "/", session: session)
            } catch {
                return errorResponse(error.localizedDescription, status: .unauthorized)
            }
        }

        router.get("/api/status") { request, _ -> Response in
            let authenticated = (try? await authentication.validate(sessionToken: sessionToken(request))) == true
            return jsonResponse(AuthenticationStatusResponse(authenticated: authenticated))
        }

        router.post("/api/login") { request, context -> Response in
            do {
                let input = try await request.decode(as: LoginRequest.self, context: context)
                let session = try await authentication.login(pin: input.pin)
                return jsonResponse(APIMessage(message: "登录成功"), session: session)
            } catch {
                return errorResponse(error.localizedDescription, status: .unauthorized)
            }
        }

        router.post("/api/logout") { request, _ -> Response in
            try? await authentication.logout(sessionToken: sessionToken(request))
            return jsonResponse(APIMessage(message: "已退出"), clearSession: true)
        }

        router.get("/api/mobile/info") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do { return jsonResponse(MobileLedgerInfo(ledgerID: try await store.mobileLedgerID())) }
            catch { return ledgerErrorResponse(error) }
        }

        router.post("/api/mobile/manual") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            let input: MobileManualRequest
            do { input = try await request.decode(as: MobileManualRequest.self, context: context) }
            catch { return errorResponse("手动记账请求格式无效", status: .badRequest) }
            do {
                let inserted = try await store.addMobileManual(input)
                return jsonResponse(CreateResponse(id: input.id.uuidString), status: inserted ? .created : .ok)
            } catch let conflict as MobileSyncConflict {
                return errorResponse(conflict.localizedDescription, status: .conflict)
            } catch { return ledgerErrorResponse(error) }
        }

        router.get("/api/dashboard") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do {
                let date = try request.uri.queryParameters.get("month")
                    .map { try parseLedgerMonth(String($0)) } ?? Date()
                return jsonResponse(try await store.dashboard(for: date))
            } catch {
                return errorResponse(error.localizedDescription, status: .badRequest)
            }
        }

        router.get("/api/categories") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do { return jsonResponse(try await store.categories()) }
            catch { return errorResponse(error.localizedDescription) }
        }

        router.get("/api/pending") { request, _ -> Response in
            await paginatedResponse(request: request, state: .pending, store: store, authentication: authentication)
        }

        router.get("/api/transactions") { request, _ -> Response in
            await paginatedResponse(request: request, state: .confirmed, store: store, authentication: authentication)
        }

        router.get("/api/scheduled-bills") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do { return jsonResponse(try await store.scheduledBills()) }
            catch { return ledgerErrorResponse(error) }
        }

        router.post("/api/scheduled-bills") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do {
                let input = try await request.decode(as: ScheduledBillRequest.self, context: context)
                let bill = try await store.createScheduledBill(
                    merchantName: input.merchantName,
                    expectedAmountMinor: input.expectedAmountMinor,
                    frequency: input.frequency,
                    nextDueDate: try validatedLedgerDateString(input.nextDueDate, field: "nextDueDate"),
                    isEnabled: input.isEnabled,
                    note: input.note
                )
                return jsonResponse(CreateResponse(id: bill.id), status: .created)
            } catch { return ledgerErrorResponse(error, defaultStatus: .badRequest) }
        }

        router.put("/api/scheduled-bills/:id") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else {
                return errorResponse("缺少固定账单编号", status: .badRequest)
            }
            do {
                let input = try await request.decode(as: ScheduledBillRequest.self, context: context)
                try await store.updateScheduledBill(
                    id: String(id),
                    merchantName: input.merchantName,
                    expectedAmountMinor: input.expectedAmountMinor,
                    frequency: input.frequency,
                    nextDueDate: try validatedLedgerDateString(input.nextDueDate, field: "nextDueDate"),
                    isEnabled: input.isEnabled,
                    note: input.note
                )
                return jsonResponse(APIMessage(message: "固定账单已更新"))
            } catch { return ledgerErrorResponse(error, defaultStatus: .badRequest) }
        }

        router.delete("/api/scheduled-bills/:id") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else {
                return errorResponse("缺少固定账单编号", status: .badRequest)
            }
            do {
                try await store.deleteScheduledBill(id: String(id))
                return jsonResponse(APIMessage(message: "固定账单已删除"))
            } catch { return ledgerErrorResponse(error, defaultStatus: .badRequest) }
        }

        router.get("/api/scheduled-bill-suggestions") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do { return jsonResponse(try await store.scheduledBillSuggestions()) }
            catch { return ledgerErrorResponse(error) }
        }

        router.post("/api/scheduled-bill-suggestions/:id/confirm") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else {
                return errorResponse("缺少固定账单建议编号", status: .badRequest)
            }
            do {
                let suggestionID = String(id)
                let body = try await request.body.collect(upTo: 64 * 1_024)
                let data = Data(body.readableBytesView)
                let input = data.isEmpty ? nil : try JSONDecoder().decode(ScheduledBillRequest.self, from: data)
                if let input {
                    guard !input.merchantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw LedgerError.invalidInput("账单商户不能为空")
                    }
                    guard input.expectedAmountMinor > 0 else {
                        throw LedgerError.invalidInput("预计金额必须大于零")
                    }
                }
                let nextDueDate = try input.map {
                    try validatedLedgerDateString($0.nextDueDate, field: "nextDueDate")
                }
                let created = try await store.confirmScheduledBillSuggestion(
                    id: suggestionID,
                    merchantName: input?.merchantName,
                    expectedAmountMinor: input?.expectedAmountMinor,
                    frequency: input?.frequency,
                    nextDueDate: nextDueDate,
                    isEnabled: input?.isEnabled ?? true,
                    note: input?.note
                )
                return jsonResponse(CreateResponse(id: created.id), status: .created)
            } catch { return ledgerErrorResponse(error, defaultStatus: .badRequest) }
        }

        router.post("/api/scheduled-bill-suggestions/:id/dismiss") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else {
                return errorResponse("缺少固定账单建议编号", status: .badRequest)
            }
            do {
                try await store.dismissScheduledBillSuggestion(id: String(id))
                return jsonResponse(APIMessage(message: "已忽略固定账单建议"))
            } catch { return ledgerErrorResponse(error, defaultStatus: .badRequest) }
        }

        router.post("/api/transactions/:id/confirm") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return errorResponse("缺少交易编号", status: .badRequest) }
            do {
                let input = try await request.decode(as: ConfirmTransactionRequest.self, context: context)
                try await store.confirm(
                    id: String(id),
                    categoryID: input.categoryID,
                    merchantNormalized: input.merchantNormalized,
                    createRule: input.createRule,
                    rememberMerchant: input.rememberMerchant ?? false
                )
                return jsonResponse(APIMessage(message: "已确认"))
            } catch { return errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.post("/api/transactions/:id/ignore") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return errorResponse("缺少交易编号", status: .badRequest) }
            do {
                try await store.ignore(id: String(id))
                return jsonResponse(APIMessage(message: "已忽略"))
            } catch { return errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.post("/api/transactions/manual") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do {
                let input = try await request.decode(as: TransactionInput.self, context: context)
                let id = try await store.addManual(
                    merchant: input.merchant,
                    amountMinor: input.amountMinor,
                    purchasedAt: try transactionDate(dateOnly: input.purchasedDate, instant: input.purchasedAt),
                    categoryID: input.categoryID,
                    note: input.note
                )
                return jsonResponse(CreateResponse(id: id), status: .created)
            } catch { return errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.put("/api/transactions/:id") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return errorResponse("缺少交易编号", status: .badRequest) }
            do {
                let input = try await request.decode(as: TransactionInput.self, context: context)
                try await store.updateTransaction(
                    id: String(id),
                    merchant: input.merchant,
                    amountMinor: input.amountMinor,
                    purchasedAt: try transactionDate(dateOnly: input.purchasedDate, instant: input.purchasedAt),
                    categoryID: input.categoryID,
                    note: input.note,
                    rememberMerchant: input.rememberMerchant ?? false
                )
                return jsonResponse(APIMessage(message: "已更新"))
            } catch { return errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.delete("/api/transactions/:id") { request, context -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return errorResponse("缺少交易编号", status: .badRequest) }
            do {
                try await store.deleteTransaction(id: String(id))
                return jsonResponse(APIMessage(message: "已删除"))
            } catch { return errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.get("/api/export.csv") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do {
                return dataResponse(
                    try await store.exportCSV(),
                    contentType: "text/csv; charset=utf-8",
                    filename: "echorecord-transactions.csv"
                )
            } catch { return errorResponse(error.localizedDescription) }
        }

        let backupHandler: @Sendable (Request, BasicRequestContext) async -> Response = { request, _ in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            do {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
                return dataResponse(
                    try await store.exportBackup(appVersion: version),
                    contentType: "application/json; charset=utf-8",
                    filename: "echorecord-backup.json"
                )
            } catch { return errorResponse(error.localizedDescription) }
        }
        router.get("/api/backup.json", use: backupHandler)
        router.get("/api/export.json", use: backupHandler)

        router.post("/api/backup/restore") { request, _ -> Response in
            guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
            if let lengthText = request.headers[.contentLength],
               let length = Int(lengthText), length > maximumBackupSize {
                return errorResponse("备份文件不能超过 50 MiB", status: .contentTooLarge)
            }
            do {
                let buffer = try await request.body.collect(upTo: maximumBackupSize)
                try await store.restoreBackup(from: Data(buffer.readableBytesView))
                await authentication.revokeAllSessions()
                _ = await authentication.resetPairingToken()
                return jsonResponse(
                    APIMessage(message: "账本已恢复，请重新登录"),
                    clearSession: true
                )
            } catch let error as LedgerError {
                return errorResponse(error.localizedDescription, status: .badRequest)
            } catch {
                return errorResponse("备份文件不能超过 50 MiB", status: .contentTooLarge)
            }
        }

        return router
    }

    private static func paginatedResponse(
        request: Request,
        state: TransactionState,
        store: LedgerStore,
        authentication: AuthenticationService
    ) async -> Response {
        guard await isAuthenticated(request, using: authentication) else { return unauthorizedResponse() }
        do {
            let query = try parseTransactionQuery(request)
            return jsonResponse(try await store.paginatedTransactions(
                state: state,
                limit: query.limit,
                cursor: query.cursor,
                from: query.from,
                before: query.before
            ))
        } catch {
            return errorResponse(error.localizedDescription, status: .badRequest)
        }
    }

    private struct TransactionQuery {
        let limit: Int
        let cursor: String?
        let from: Date?
        let before: Date?
    }

    private static func parseTransactionQuery(_ request: Request) throws -> TransactionQuery {
        let parameters = request.uri.queryParameters
        let limit: Int
        if let rawLimit = parameters.get("limit") {
            guard let parsed = Int(rawLimit), (1...200).contains(parsed) else {
                throw LedgerError.invalidInput("limit 必须是 1 到 200 的整数")
            }
            limit = parsed
        } else {
            limit = 50
        }

        let from = try parameters.get("from").map { try parseLedgerDate(String($0), field: "from") }
        let inclusiveTo = try parameters.get("to").map { try parseLedgerDate(String($0), field: "to") }
        let before = inclusiveTo.flatMap { ledgerCalendar.date(byAdding: .day, value: 1, to: $0) }
        if let from, let before, from >= before {
            throw LedgerError.invalidInput("起始日期不能晚于结束日期")
        }
        let cursor = parameters.get("cursor").map { String($0) }
        if cursor?.isEmpty == true { throw LedgerError.invalidInput("cursor 无效") }
        return TransactionQuery(limit: limit, cursor: cursor, from: from, before: before)
    }

    private static let ledgerCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }()

    private static func parseLedgerDate(_ value: String, field: String) throws -> Date {
        guard value.utf8.count == 10 else { throw LedgerError.invalidInput("\(field) 必须使用 YYYY-MM-DD") }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = ledgerCalendar.date(from: DateComponents(year: year, month: month, day: day)),
              ledgerCalendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day)
        else { throw LedgerError.invalidInput("\(field) 必须是有效的 YYYY-MM-DD 日期") }
        return date
    }

    private static func validatedLedgerDateString(_ value: String, field: String) throws -> String {
        _ = try parseLedgerDate(value, field: field)
        return value
    }

    private static func parseLedgerMonth(_ value: String) throws -> Date {
        guard value.utf8.count == 7 else { throw LedgerError.invalidInput("month 必须使用 YYYY-MM") }
        return try parseLedgerDate("\(value)-01", field: "month")
    }

    private static func transactionDate(dateOnly: String?, instant: Date?) throws -> Date {
        if let dateOnly {
            let startOfDay = try parseLedgerDate(dateOnly, field: "purchasedDate")
            guard let midday = ledgerCalendar.date(byAdding: .hour, value: 12, to: startOfDay) else {
                throw LedgerError.invalidInput("purchasedDate 无效")
            }
            return midday
        }
        guard let instant else {
            throw LedgerError.invalidInput("缺少交易日期")
        }
        return instant
    }

    private static func isAuthenticated(_ request: Request, using authentication: AuthenticationService) async -> Bool {
        (try? await authentication.validate(sessionToken: sessionToken(request))) == true
    }

    private static func sessionToken(_ request: Request) -> String? {
        guard let header = request.headers[.cookie] else { return nil }
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == "smsledger_session" {
                return String(pair[1])
            }
        }
        return nil
    }

    private static func jsonResponse<T: Encodable>(
        _ value: T,
        status: HTTPResponse.Status = .ok,
        session: String? = nil,
        clearSession: Bool = false
    ) -> Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return errorResponse("响应编码失败") }
        var headers: HTTPFields = [.contentType: "application/json; charset=utf-8", .cacheControl: "no-store"]
        if let session {
            headers[.setCookie] = sessionCookie(session)
        } else if clearSession {
            headers[.setCookie] = "smsledger_session=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
        }
        addSecurityHeaders(to: &headers)
        return Response(status: status, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }

    private static func errorResponse(_ message: String, status: HTTPResponse.Status = .internalServerError) -> Response {
        jsonResponse(APIMessage(message: message), status: status)
    }

    private static func unauthorizedResponse() -> Response {
        errorResponse("需要登录", status: .unauthorized)
    }

    private static func ledgerErrorResponse(
        _ error: Error,
        defaultStatus: HTTPResponse.Status = .internalServerError
    ) -> Response {
        if let ledgerError = error as? LedgerError {
            switch ledgerError {
            case .notFound:
                return errorResponse(ledgerError.localizedDescription, status: .notFound)
            case .invalidInput, .invalidState, .unsupportedBackupVersion:
                return errorResponse(ledgerError.localizedDescription, status: .badRequest)
            case .database, .staleDataset:
                break
            }
        }
        return errorResponse(error.localizedDescription, status: defaultStatus)
    }

    private static func redirectResponse(to location: String, session: String) -> Response {
        var headers: HTTPFields = [
            .location: location,
            .setCookie: sessionCookie(session),
            .cacheControl: "no-store"
        ]
        addSecurityHeaders(to: &headers)
        return Response(status: .seeOther, headers: headers, body: .init(byteBuffer: ByteBuffer()))
    }

    private static func sessionCookie(_ session: String) -> String {
        "smsledger_session=\(session); Path=/; HttpOnly; SameSite=Strict; Max-Age=43200"
    }

    private static func resourceResponse(name: String, extension fileExtension: String, contentType: String) -> Response {
        let url = Bundle.main.url(forResource: name, withExtension: fileExtension, subdirectory: "Web")
            ?? Bundle.main.url(forResource: name, withExtension: fileExtension)
        guard let url, let data = try? Data(contentsOf: url) else {
            return errorResponse("缺少网页资源：\(name).\(fileExtension)")
        }
        return dataResponse(data, contentType: contentType)
    }

    private static func dataResponse(_ data: Data, contentType: String, filename: String? = nil) -> Response {
        var headers: HTTPFields = [.contentType: contentType, .cacheControl: "no-store"]
        if let filename {
            headers[HTTPField.Name("Content-Disposition")!] = "attachment; filename=\"\(filename)\""
        }
        addSecurityHeaders(to: &headers)
        return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }

    private static func addSecurityHeaders(to headers: inout HTTPFields) {
        headers[HTTPField.Name("Content-Security-Policy")!] = "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; connect-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'"
        headers[HTTPField.Name("X-Content-Type-Options")!] = "nosniff"
        headers[HTTPField.Name("Referrer-Policy")!] = "no-referrer"
        headers[HTTPField.Name("X-Frame-Options")!] = "DENY"
    }
}
