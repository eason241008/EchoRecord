import Foundation
import Hummingbird

actor WebServerController {
    private let store: LedgerStore
    private let authentication: AuthenticationService
    private var serverTask: Task<Void, Never>?
    private(set) var host: String?
    private(set) var port: Int = 8787

    init(store: LedgerStore, authentication: AuthenticationService) {
        self.store = store
        self.authentication = authentication
    }

    func start(host: String, port: Int = 8787) {
        guard self.host != host || self.port != port || serverTask == nil else { return }
        serverTask?.cancel()
        self.host = host
        self.port = port
        let router = buildRouter()
        let application = Application(
            router: router,
            configuration: .init(address: .hostname(host, port: port))
        )
        serverTask = Task {
            do {
                try await application.runService()
            } catch is CancellationError {
                // Expected when the hotspot address changes or the app quits.
            } catch {
                NSLog("MacSMSLedger web server stopped: %@", error.localizedDescription)
            }
        }
    }

    func stop() {
        serverTask?.cancel()
        serverTask = nil
        host = nil
    }

    private func buildRouter() -> Router<BasicRequestContext> {
        let router = Router()

        router.get("/") { _, _ -> Response in
            Self.resourceResponse(name: "index", extension: "html", contentType: "text/html; charset=utf-8")
        }
        router.get("/styles.css") { _, _ -> Response in
            Self.resourceResponse(name: "styles", extension: "css", contentType: "text/css; charset=utf-8")
        }
        router.get("/app.js") { _, _ -> Response in
            Self.resourceResponse(name: "app", extension: "js", contentType: "text/javascript; charset=utf-8")
        }

        router.get("/pair") { request, _ -> Response in
            guard let token = request.uri.queryParameters.get("t") else {
                return Self.errorResponse("缺少配对令牌", status: .badRequest)
            }
            do {
                let session = try await self.authentication.pair(token: String(token))
                return Self.redirectResponse(to: "/", session: session)
            } catch {
                return Self.errorResponse(error.localizedDescription, status: .unauthorized)
            }
        }

        router.get("/api/status") { request, _ -> Response in
            let authenticated = (try? await self.authentication.validate(sessionToken: Self.sessionToken(request))) == true
            return Self.jsonResponse(AuthenticationStatusResponse(authenticated: authenticated))
        }

        router.post("/api/login") { request, context -> Response in
            do {
                let input = try await request.decode(as: LoginRequest.self, context: context)
                let session = try await self.authentication.login(pin: input.pin)
                return Self.jsonResponse(APIMessage(message: "登录成功"), session: session)
            } catch {
                return Self.errorResponse(error.localizedDescription, status: .unauthorized)
            }
        }

        router.post("/api/logout") { request, _ -> Response in
            try? await self.authentication.logout(sessionToken: Self.sessionToken(request))
            return Self.jsonResponse(
                APIMessage(message: "已退出"),
                clearSession: true
            )
        }

        router.get("/api/dashboard") { request, _ -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do { return Self.jsonResponse(try await self.store.dashboard()) }
            catch { return Self.errorResponse(error.localizedDescription) }
        }

        router.get("/api/categories") { request, _ -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do { return Self.jsonResponse(try await self.store.categories()) }
            catch { return Self.errorResponse(error.localizedDescription) }
        }

        router.get("/api/pending") { request, _ -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do { return Self.jsonResponse(try await self.store.transactions(state: .pending)) }
            catch { return Self.errorResponse(error.localizedDescription) }
        }

        router.get("/api/transactions") { request, _ -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do { return Self.jsonResponse(try await self.store.transactions(state: .confirmed)) }
            catch { return Self.errorResponse(error.localizedDescription) }
        }

        router.post("/api/transactions/:id/confirm") { request, context -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return Self.errorResponse("缺少交易编号", status: .badRequest) }
            do {
                let input = try await request.decode(as: ConfirmTransactionRequest.self, context: context)
                try await self.store.confirm(
                    id: String(id),
                    categoryID: input.categoryID,
                    merchantNormalized: input.merchantNormalized,
                    createRule: input.createRule
                )
                return Self.jsonResponse(APIMessage(message: "已确认"))
            } catch { return Self.errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.post("/api/transactions/:id/ignore") { request, context -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return Self.errorResponse("缺少交易编号", status: .badRequest) }
            do {
                try await self.store.ignore(id: String(id))
                return Self.jsonResponse(APIMessage(message: "已忽略"))
            } catch { return Self.errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.post("/api/transactions/manual") { request, context -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do {
                let input = try await request.decode(as: ManualTransactionRequest.self, context: context)
                let id = try await self.store.addManual(
                    merchant: input.merchant,
                    amountMinor: input.amountMinor,
                    purchasedAt: input.purchasedAt,
                    categoryID: input.categoryID,
                    note: input.note
                )
                return Self.jsonResponse(CreateResponse(id: id), status: .created)
            } catch { return Self.errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.put("/api/transactions/:id") { request, context -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return Self.errorResponse("缺少交易编号", status: .badRequest) }
            do {
                let input = try await request.decode(as: UpdateTransactionRequest.self, context: context)
                try await self.store.updateTransaction(
                    id: String(id),
                    merchant: input.merchant,
                    amountMinor: input.amountMinor,
                    purchasedAt: input.purchasedAt,
                    categoryID: input.categoryID,
                    note: input.note
                )
                return Self.jsonResponse(APIMessage(message: "已更新"))
            } catch { return Self.errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.delete("/api/transactions/:id") { request, context -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            guard let id = context.parameters.get("id") else { return Self.errorResponse("缺少交易编号", status: .badRequest) }
            do {
                try await self.store.deleteTransaction(id: String(id))
                return Self.jsonResponse(APIMessage(message: "已删除"))
            } catch { return Self.errorResponse(error.localizedDescription, status: .badRequest) }
        }

        router.get("/api/export.csv") { request, _ -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do {
                return Self.dataResponse(
                    try await self.store.exportCSV(),
                    contentType: "text/csv; charset=utf-8",
                    filename: "sms-ledger.csv"
                )
            } catch { return Self.errorResponse(error.localizedDescription) }
        }

        router.get("/api/export.json") { request, _ -> Response in
            guard await self.isAuthenticated(request) else { return Self.unauthorizedResponse() }
            do {
                return Self.dataResponse(
                    try await self.store.exportJSON(),
                    contentType: "application/json; charset=utf-8",
                    filename: "sms-ledger.json"
                )
            } catch { return Self.errorResponse(error.localizedDescription) }
        }
        return router
    }

    private func isAuthenticated(_ request: Request) async -> Bool {
        (try? await authentication.validate(sessionToken: Self.sessionToken(request))) == true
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
        guard let data = try? encoder.encode(value) else {
            return errorResponse("响应编码失败")
        }
        var headers: HTTPFields = [.contentType: "application/json; charset=utf-8", .cacheControl: "no-store"]
        if let session {
            headers[.setCookie] = "smsledger_session=\(session); Path=/; HttpOnly; SameSite=Strict; Max-Age=43200"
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

    private static func redirectResponse(to location: String, session: String) -> Response {
        var headers: HTTPFields = [
            .location: location,
            .setCookie: "smsledger_session=\(session); Path=/; HttpOnly; SameSite=Strict; Max-Age=43200"
        ]
        headers[.cacheControl] = "no-store"
        addSecurityHeaders(to: &headers)
        return Response(status: .seeOther, headers: headers, body: .init(byteBuffer: ByteBuffer(string: "")))
    }

    private static func resourceResponse(name: String, extension fileExtension: String, contentType: String) -> Response {
        let url = Bundle.main.url(forResource: name, withExtension: fileExtension, subdirectory: "Web")
            ?? Bundle.main.url(forResource: name, withExtension: fileExtension)
        guard let url,
              let data = try? Data(contentsOf: url) else {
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
