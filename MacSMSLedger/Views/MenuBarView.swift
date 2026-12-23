import SwiftUI

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @State private var showPairing = false
    @State private var revealPIN = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("EchoRecord").font(.headline)
                Spacer()
                if model.pendingCount > 0 {
                    Text("\(model.pendingCount) 待确认")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.orange.opacity(0.16), in: Capsule())
                }
            }
            status
            Divider()
            webAccess
            Divider()
            HStack {
                settings
                Spacer()
                Button("退出") { model.quit() }
            }
        }
        .padding(16)
        .frame(width: 340)
        .onDisappear {
            revealPIN = false
            showPairing = false
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.scanError {
                errorLabel(error.localizedDescription)
                if case MessagesReaderError.permissionDenied = error {
                    Button("打开完全磁盘访问设置") { model.openFullDiskAccessSettings() }
                        .buttonStyle(.link)
                }
            } else {
                Label(model.statusText, systemImage: model.isPaused ? "pause.circle" : "checkmark.circle")
                    .font(.subheadline)
            }
            if let message = model.actionErrorText { errorLabel(message) }
            if model.upcomingBillCount > 0 {
                Label(
                    "本月待付 \(model.upcomingBillCount) 项 · \(Self.money(model.upcomingBillMinor))",
                    systemImage: "calendar.badge.clock"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var webAccess: some View {
        switch model.webServiceStatus {
        case .failed(let message):
            errorLabel(message)
            Button("重试网页服务") { model.refreshNetwork() }
        case .starting:
            ProgressView("正在启动网页服务…").controlSize(.small)
        case .stopped:
            Button("启动网页服务") { model.refreshNetwork() }
        case .running:
            HStack {
                Button("打开账本") { model.openWebDashboard() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.serverURL == nil)
                Spacer()
                if !model.networkBinding.isLocalOnly {
                    Button(showPairing ? "收起二维码" : "手机配对") {
                        showPairing.toggle()
                        if showPairing { model.regeneratePairingLink() }
                    }
                }
            }
            if model.networkBinding.isLocalOnly {
                Text("仅本机可用。连接 iPhone 热点后可配对手机。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if showPairing, let url = model.pairingURL {
                QRCodeView(value: url.absoluteString)
                    .frame(width: 190, height: 190)
                    .frame(maxWidth: .infinity)
                Text("用 iPhone 扫码配对，二维码仅可用一次。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("网页 PIN")
                Text(revealPIN ? model.pin : "••••••").monospacedDigit()
                Button(revealPIN ? "隐藏" : "显示") { revealPIN.toggle() }
                    .buttonStyle(.link)
            }
            .font(.caption)
        }
    }

    private var settings: some View {
        Menu("设置与更多") {
            Toggle("登录 Mac 后自动启动", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            Divider()
            if let date = model.lastScanAt {
                Text("上次扫描：\(date.formatted(date: .omitted, time: .standard))")
            }
            Button(model.isPaused ? "继续扫描" : "暂停扫描") { model.togglePaused() }
            Button("立即扫描") { model.scanNow() }.disabled(model.isPaused)
            Divider()
            Text(model.networkBinding.displayName)
            if let url = model.serverURL {
                Button("复制账本地址") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
            Button("刷新地址") { model.refreshNetwork() }
            Button("重置 PIN 并退出所有会话") { model.resetPIN() }
        }
        .fixedSize()
    }

    private static func money(_ minor: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "AUD"
        formatter.locale = Locale(identifier: "en_AU")
        return formatter.string(from: NSNumber(value: Double(minor) / 100)) ?? "A$0.00"
    }
}
