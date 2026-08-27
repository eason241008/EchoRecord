import SwiftUI

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @State private var showPairing = false
    @State private var revealPIN = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            status
            if let error = model.errorText {
                errorCard(error)
            }
            controls
            Divider()
            webAccess
            Divider()
            footer
        }
        .padding(16)
        .frame(width: showPairing ? 390 : 340)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("短信账本").font(.headline)
                Text("本地运行 · Messages 只读")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.pendingCount > 0 {
                Text("\(model.pendingCount) 待确认")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.orange.opacity(0.16), in: Capsule())
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(model.statusText, systemImage: model.isPaused ? "pause.circle" : "checkmark.circle")
                .font(.subheadline)
            if let date = model.lastScanAt {
                Text("上次扫描：\(date.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("网页：\(model.networkBinding.displayName)")
                .font(.caption).foregroundStyle(.secondary)
            Label(model.webServiceStatus.displayText, systemImage: webStatusIcon)
                .font(.caption)
                .foregroundStyle(webStatusColor)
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

    private func errorCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
            if case .failed = model.webServiceStatus {
                Button("重试网页服务") { model.refreshNetwork() }
                    .buttonStyle(.link)
                    .font(.caption)
            } else {
                Button("打开完全磁盘访问设置") { model.openFullDiskAccessSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .padding(10)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var controls: some View {
        HStack {
            Button(model.isPaused ? "继续扫描" : "暂停扫描") { model.togglePaused() }
            Button("立即扫描") { model.scanNow() }.disabled(model.isPaused)
            Spacer()
            Button("刷新地址") { model.refreshNetwork() }
        }
    }

    private var webAccess: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("iPhone 网页").font(.subheadline.weight(.semibold))
                Spacer()
                Button(showPairing ? "收起二维码" : "显示二维码") { showPairing.toggle() }
            }
            if case .failed(let message) = model.webServiceStatus {
                Text("网页服务暂不可用：\(message)")
                    .font(.caption).foregroundStyle(.red)
                Button("重新启动网页服务") { model.refreshNetwork() }
            } else if model.webServiceStatus == .starting {
                ProgressView("正在启动网页服务…")
                    .font(.caption)
            } else if model.webServiceStatus == .stopped {
                Text("网页服务尚未启动。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("启动网页服务") { model.refreshNetwork() }
            } else if model.networkBinding.isLocalOnly {
                Text("未检测到个人热点或私有局域网。请先让 Mac 连接 iPhone 热点，再刷新地址。")
                    .font(.caption).foregroundStyle(.orange)
            } else if let url = model.serverURL {
                Text(url.absoluteString)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                if showPairing, let pairingURL = model.pairingURL {
                    QRCodeView(value: pairingURL.absoluteString)
                        .frame(width: 190, height: 190)
                        .frame(maxWidth: .infinity)
                    Text("二维码只能使用一次。手机配对成功后会自动作废。")
                        .font(.caption2).foregroundStyle(.secondary)
                    Button("重新生成配对二维码") { model.regeneratePairingLink() }
                        .frame(maxWidth: .infinity)
                }
                HStack {
                    Text("网页 PIN：")
                    Text(revealPIN ? model.pin : "••••••")
                        .font(.body.monospaced().weight(.semibold))
                    Button(revealPIN ? "隐藏" : "显示") { revealPIN.toggle() }
                        .buttonStyle(.link)
                    Spacer()
                    Button("重置 PIN") { model.resetPIN() }
                }
                .font(.caption)
                Button("在 Mac 浏览器中打开账本") { model.openWebDashboard() }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var webStatusIcon: String {
        switch model.webServiceStatus {
        case .stopped: return "stop.circle"
        case .starting: return "clock"
        case .running: return "network"
        case .failed: return "xmark.circle.fill"
        }
    }

    private var webStatusColor: Color {
        switch model.webServiceStatus {
        case .running: return .green
        case .failed: return .red
        case .starting: return .orange
        case .stopped: return .secondary
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Toggle("登录 Mac 后自动启动", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            HStack {
                Text("数据不离开这台 Mac")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("退出") { model.quit() }
            }
        }
    }

    private static func money(_ minor: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "AUD"
        formatter.locale = Locale(identifier: "en_AU")
        return formatter.string(from: NSNumber(value: Double(minor) / 100)) ?? "A$0.00"
    }
}
