import AppKit
import Combine
import Foundation
import ServiceManagement

enum AppWebServiceStatus: Equatable {
    case stopped
    case starting
    case running
    case failed(String)

    var displayText: String {
        switch self {
        case .stopped: return "网页服务：已停止"
        case .starting: return "网页服务：正在启动…"
        case .running: return "网页服务：运行中"
        case .failed: return "网页服务：启动失败"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    private struct Dependencies {
        let store: LedgerStore
        let authentication: AuthenticationService
        let scanner: MessageScanner
        let webServer: WebServerController
    }

    @Published var statusText = "正在启动…"
    @Published var errorText: String?
    @Published var lastScanAt: Date?
    @Published var pendingCount = 0
    @Published var upcomingBillCount = 0
    @Published var upcomingBillMinor: Int64 = 0
    @Published var isPaused = false
    @Published var networkBinding = NetworkBinding(interface: "lo0", address: "127.0.0.1", isLocalOnly: true)
    @Published var serverURL: URL?
    @Published var pairingURL: URL?
    @Published var pin = "------"
    @Published var launchAtLogin = false
    @Published private(set) var webServiceStatus: AppWebServiceStatus = .stopped

    private let dependencies: Dependencies?
    private var store: LedgerStore { dependencies!.store }
    private var authentication: AuthenticationService { dependencies!.authentication }
    private var scanner: MessageScanner { dependencies!.scanner }
    private var webServer: WebServerController { dependencies!.webServer }
    private var lifecycleTask: Task<Void, Never>?
    private var activeScanTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var scanErrorText: String?
    private var webServerErrorText: String?
    private var actionErrorText: String?

    init() {
        // Hosted unit tests launch the app executable. Keep that host inert so
        // tests cannot scan the real Messages database or mutate user state.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            dependencies = nil
            return
        }

        do {
            let supportURL = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("MacSMSLedger", isDirectory: true)
            let store = try LedgerStore(databaseURL: supportURL.appendingPathComponent("ledger.sqlite3"))
            let authentication = try AuthenticationService()
            self.dependencies = Dependencies(
                store: store,
                authentication: authentication,
                scanner: MessageScanner(reader: MessagesDatabaseReader(), store: store),
                webServer: WebServerController(store: store, authentication: authentication)
            )
        } catch {
            fatalError("无法初始化短信账本：\(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        lifecycleTask = Task { [weak self] in
            await self?.start()
        }
    }

    func togglePaused() {
        guard dependencies != nil else { return }
        isPaused.toggle()
        if isPaused {
            cancelActiveScan()
            statusText = "扫描已暂停"
        } else {
            statusText = "正在恢复扫描…"
            _ = scheduleScan(restartingCurrent: true)
        }
    }

    func scanNow() {
        guard dependencies != nil, !isPaused else { return }
        _ = scheduleScan(restartingCurrent: true)
    }

    func refreshNetwork() {
        guard dependencies != nil else { return }
        Task { await updateWebServer(force: true) }
    }

    func regeneratePairingLink() {
        guard dependencies != nil, webServiceStatus == .running else { return }
        Task {
            _ = await authentication.resetPairingToken()
            await updatePairingURL()
        }
    }

    func resetPIN() {
        guard dependencies != nil else { return }
        Task {
            do {
                pin = try await authentication.resetPIN()
                actionErrorText = nil
                refreshErrorText()
                statusText = "PIN 已重置，所有网页会话已退出"
            } catch {
                actionErrorText = error.localizedDescription
                refreshErrorText()
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
            actionErrorText = nil
            refreshErrorText()
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            actionErrorText = "设置登录项失败。请先把 App 移到“应用程序”文件夹：\(error.localizedDescription)"
            refreshErrorText()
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
        lifecycleTask?.cancel()
        cancelActiveScan()
        if dependencies != nil {
            Task { await webServer.stop() }
        }
        NSApplication.shared.terminate(nil)
    }

    private func start() async {
        do { pin = try await authentication.currentPIN() }
        catch {
            actionErrorText = error.localizedDescription
            refreshErrorText()
        }
        await updateWebServer(force: true)
        await refreshPendingCount()
        await refreshPlanningSummary()

        while !Task.isCancelled {
            if !isPaused, let task = scheduleScan(restartingCurrent: false) {
                await task.value
            }
            guard !Task.isCancelled else { break }
            await updateWebServer(force: false)
            await refreshPlanningSummary()
            do { try await Task.sleep(for: .seconds(10)) }
            catch { break }
        }
    }

    private func scheduleScan(restartingCurrent: Bool) -> Task<Void, Never>? {
        guard dependencies != nil, !isPaused else { return nil }
        if !restartingCurrent, let activeScanTask { return activeScanTask }

        scanGeneration &+= 1
        let generation = scanGeneration
        activeScanTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performScan(generation: generation)
        }
        activeScanTask = task
        return task
    }

    private func cancelActiveScan() {
        scanGeneration &+= 1
        activeScanTask?.cancel()
        activeScanTask = nil
    }

    private func performScan(generation: Int) async {
        defer {
            if generation == scanGeneration { activeScanTask = nil }
        }
        guard generation == scanGeneration, !Task.isCancelled, !isPaused else { return }
        statusText = "正在只读扫描短信…"
        do {
            let outcome = try await scanner.scanOnce()
            try Task.checkCancellation()
            guard generation == scanGeneration, !isPaused else { return }
            lastScanAt = Date()
            scanErrorText = nil
            refreshErrorText()
            if outcome.recognized > 0 {
                statusText = "新增 \(outcome.recognized) 笔待确认交易"
            } else if outcome.scanned > 0 {
                statusText = "已检查 \(outcome.scanned) 条新信息"
            } else {
                statusText = "运行正常，没有新短信"
            }
            await refreshPendingCount()
            await refreshPlanningSummary()
        } catch is CancellationError {
            return
        } catch {
            guard generation == scanGeneration, !isPaused else { return }
            statusText = "扫描暂不可用"
            scanErrorText = error.localizedDescription
            refreshErrorText()
            await refreshPendingCount()
        }
    }

    private func refreshPendingCount() async {
        do { pendingCount = try await store.pendingCount() }
        catch {
            scanErrorText = error.localizedDescription
            refreshErrorText()
        }
    }

    private func refreshPlanningSummary() async {
        do {
            let summary = try await store.dashboard()
            let unpaid = summary.scheduledOccurrences.filter { !$0.isPaid }
            upcomingBillCount = unpaid.count
            upcomingBillMinor = summary.scheduledRemainingMinor
        } catch {
            actionErrorText = error.localizedDescription
            refreshErrorText()
        }
    }

    private func updateWebServer(force: Bool) async {
        let newBinding = NetworkAddress.preferredBinding()
        if !force, newBinding == networkBinding {
            let currentState = await webServer.state
            switch currentState {
            case .running(let host, let port) where host == newBinding.address && port == 8787:
                await consumeWebServerState(currentState, binding: newBinding)
                return
            case .failed, .starting, .stopped:
                await consumeWebServerState(currentState, binding: newBinding)
                return
            case .running:
                break
            }
        }

        networkBinding = newBinding
        webServiceStatus = .starting
        serverURL = nil
        pairingURL = nil
        webServerErrorText = nil
        refreshErrorText()

        let state = await webServer.start(host: newBinding.address, port: 8787)
        await consumeWebServerState(state, binding: newBinding)
    }

    private func consumeWebServerState(
        _ state: WebServerState,
        binding: NetworkBinding
    ) async {
        switch state {
        case .running(_, let port):
            webServiceStatus = .running
            webServerErrorText = nil
            let advertisedHost = NetworkAddress.advertisedHost(for: binding)
            serverURL = URL(string: "http://\(advertisedHost):\(port)")
            refreshErrorText()
            await updatePairingURL()
        case .failed(let message):
            webServiceStatus = .failed(message)
            serverURL = nil
            pairingURL = nil
            webServerErrorText = "\(message)。请点击“刷新地址”重试。"
            refreshErrorText()
        case .starting:
            webServiceStatus = .starting
            serverURL = nil
            pairingURL = nil
        case .stopped:
            webServiceStatus = .stopped
            serverURL = nil
            pairingURL = nil
            webServerErrorText = nil
            refreshErrorText()
        }
    }

    private func updatePairingURL() async {
        guard webServiceStatus == .running, let serverURL else {
            pairingURL = nil
            return
        }
        let token = await authentication.currentPairingToken()
        var components = URLComponents(url: serverURL.appendingPathComponent("pair"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "t", value: token)]
        pairingURL = components?.url
    }

    private func refreshErrorText() {
        errorText = actionErrorText ?? webServerErrorText ?? scanErrorText
    }
}
