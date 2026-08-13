import AppKit
import Combine
import Foundation
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    @Published var statusText = "正在启动…"
    @Published var errorText: String?
    @Published var lastScanAt: Date?
    @Published var pendingCount = 0
    @Published var isPaused = false
    @Published var networkBinding = NetworkBinding(interface: "lo0", address: "127.0.0.1", isLocalOnly: true)
    @Published var serverURL: URL?
    @Published var pairingURL: URL?
    @Published var pin = "------"
    @Published var launchAtLogin = false

    private let store: LedgerStore
    private let authentication: AuthenticationService
    private let scanner: MessageScanner
    private let webServer: WebServerController
    private var scanTask: Task<Void, Never>?

    init() {
        do {
            let supportURL = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("MacSMSLedger", isDirectory: true)
            let store = try LedgerStore(databaseURL: supportURL.appendingPathComponent("ledger.sqlite3"))
            let authentication = try AuthenticationService()
            self.store = store
            self.authentication = authentication
            self.scanner = MessageScanner(reader: MessagesDatabaseReader(), store: store)
            self.webServer = WebServerController(store: store, authentication: authentication)
        } catch {
            fatalError("无法初始化短信账本：\(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        scanTask = Task { [weak self] in
            await self?.start()
        }
    }

    func togglePaused() {
        isPaused.toggle()
        statusText = isPaused ? "扫描已暂停" : "等待下一次扫描"
    }

    func scanNow() {
        guard !isPaused else { return }
        Task { await performScan() }
    }

    func refreshNetwork() {
        Task { await updateWebServer(force: true) }
    }

    func regeneratePairingLink() {
        Task {
            _ = await authentication.resetPairingToken()
            await updatePairingURL()
        }
    }

    func resetPIN() {
        Task {
            do {
                pin = try await authentication.resetPIN()
                errorText = nil
                statusText = "PIN 已重置，所有网页会话已退出"
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
            errorText = nil
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorText = "设置登录项失败。请先把 App 移到“应用程序”文件夹：\(error.localizedDescription)"
        }
    }

    func openWebDashboard() {
        guard let serverURL else { return }
        NSWorkspace.shared.open(serverURL)
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func quit() {
        scanTask?.cancel()
        Task { await webServer.stop() }
        NSApplication.shared.terminate(nil)
    }

    private func start() async {
        do { pin = try await authentication.currentPIN() }
        catch { errorText = error.localizedDescription }
        await updateWebServer(force: true)
        await refreshPendingCount()

        while !Task.isCancelled {
            if !isPaused { await performScan() }
            await updateWebServer(force: false)
            try? await Task.sleep(for: .seconds(10))
        }
    }

    private func performScan() async {
        statusText = "正在只读扫描短信…"
        do {
            let outcome = try await scanner.scanOnce()
            lastScanAt = Date()
            errorText = nil
            if outcome.recognized > 0 {
                statusText = "新增 \(outcome.recognized) 笔待确认交易"
            } else if outcome.scanned > 0 {
                statusText = "已检查 \(outcome.scanned) 条新信息"
            } else {
                statusText = "运行正常，没有新短信"
            }
            await refreshPendingCount()
        } catch {
            statusText = "扫描暂不可用"
            errorText = error.localizedDescription
        }
    }

    private func refreshPendingCount() async {
        do { pendingCount = try await store.pendingCount() }
        catch { errorText = error.localizedDescription }
    }

    private func updateWebServer(force: Bool) async {
        let newBinding = NetworkAddress.preferredBinding()
        guard force || newBinding != networkBinding || serverURL == nil else { return }
        networkBinding = newBinding
        await webServer.start(host: newBinding.address, port: 8787)
        let advertisedHost = NetworkAddress.advertisedHost(for: newBinding)
        serverURL = URL(string: "http://\(advertisedHost):8787")
        await updatePairingURL()
    }

    private func updatePairingURL() async {
        guard let serverURL else { pairingURL = nil; return }
        let token = await authentication.currentPairingToken()
        var components = URLComponents(url: serverURL.appendingPathComponent("pair"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "t", value: token)]
        pairingURL = components?.url
    }
}
