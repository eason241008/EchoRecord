import SwiftUI

// Match the existing ledger's two palettes and follow the system at runtime.
enum LedgerStyle {
    static let ink = adaptive(0x172234, 0xF4F4F6)
    static let muted = adaptive(0x606C80, 0xA4A5B7)
    static let paper = adaptive(0xF7F8FC, 0x15161D)
    static let card = adaptive(0xFFFFFF, 0x22232D)
    static let line = adaptive(0xE1E6EF, 0x343541)
    static let accent = adaptive(0x1666DF, 0xBCA5FF)
    static let onAccent = adaptive(0xFFFFFF, 0x1E1437)
    static let positive = adaptive(0x057662, 0x89E5CF)
    static let danger = adaptive(0xBA3340, 0xFF989C)
    static let bar = adaptive(0xCEDDF7, 0x49495E)
    static let navigation = adaptive(0xFFFFFF, 0x1D1E27)
    static let series = [
        adaptive(0x4285F4, 0xBCA5FF), adaptive(0x43BBA7, 0x89E5CF),
        adaptive(0xF4AD40, 0xF1B783), adaptive(0xA992E6, 0x88A7F2),
    ]

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(
            uiColor: UIColor { traits in
                let rgb = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
            })
    }
}

extension View {
    func ledgerCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LedgerStyle.card, in: RoundedRectangle(cornerRadius: 17))
            .shadow(color: .black.opacity(0.025), radius: 7, y: 3)
    }
}

struct LedgerButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .foregroundStyle(LedgerStyle.onAccent)
            .background(LedgerStyle.accent, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

func currencyText(_ minor: Int64) -> String {
    (Decimal(minor) / 100).formatted(.currency(code: "AUD").locale(Locale(identifier: "en_US")))
}

struct RootView: View {
    @EnvironmentObject private var store: MobileStore
    @State private var showConnection = false
    @State private var showEntry = false

    var body: some View {
        TabView {
            page {
                OverviewView(add: { showEntry = true })
            }
            .tabItem { Label("概览", systemImage: "square.grid.2x2") }

            page {
                PendingView(connect: { showConnection = true })
            }
            .tabItem { Label("待确认", systemImage: "tray") }
            .badge(store.pending.count)

            page {
                HistoryView(add: { showEntry = true })
            }
            .tabItem { Label("流水", systemImage: "list.bullet.rectangle") }
        }
        .sheet(isPresented: $showConnection) { ConnectionView() }
        .sheet(isPresented: $showEntry) { ManualEntryView() }
        .tint(LedgerStyle.accent)
        .environment(\.timeZone, LedgerClock.calendar.timeZone)
        .environment(\.calendar, LedgerClock.calendar)
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content()
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .environment(\.openLedgerConnection, { showConnection = true })
        .refreshable {
            if store.address.isEmpty { showConnection = true } else { await store.sync() }
        }
        .background(LedgerStyle.paper)
        .foregroundStyle(LedgerStyle.ink)
        .toolbarBackground(LedgerStyle.navigation, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}

private struct ConnectionActionKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    fileprivate var openLedgerConnection: () -> Void {
        get { self[ConnectionActionKey.self] }
        set { self[ConnectionActionKey.self] = newValue }
    }
}

struct PageHeading<Controls: View>: View {
    @EnvironmentObject private var store: MobileStore
    @Environment(\.openLedgerConnection) private var connect
    let title: String
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer(minLength: 0)
                    controls().fixedSize()
                    connection
                }
                VStack(alignment: .leading) {
                    HStack {
                        heading
                        Spacer()
                        connection
                    }
                    controls()
                }
            }
            if let message = store.errorMessage {
                Button(action: connect) {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.footnote).multilineTextAlignment(.leading)
                        .foregroundStyle(LedgerStyle.danger)
                }
            } else if !store.isConnected || !store.queuedIDs.isEmpty || store.isSyncing {
                Button(action: connect) {
                    Text(status).font(.footnote).foregroundStyle(LedgerStyle.muted)
                }
            }
        }
    }

    private var status: String {
        let prefix = store.isSyncing ? "正在同步" : store.isConnected ? "已连接 Mac" : "离线模式"
        if !store.queuedIDs.isEmpty { return "\(prefix) · \(store.queuedIDs.count) 笔待上传" }
        if store.isSyncing { return prefix }
        return store.address.isEmpty ? "离线可记账 · 轻点连接 Mac" : "离线模式 · 显示上次同步的记录"
    }

    private var heading: some View {
        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    private var connection: some View {
        Button(action: connect) {
            Group {
                if store.isSyncing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: store.isConnected ? "checkmark.icloud" : "macbook")
                        .font(.body.weight(.medium))
                        .foregroundStyle(store.isConnected ? LedgerStyle.positive : LedgerStyle.accent)
                }
            }
            .frame(width: 44, height: 36)
            .background(LedgerStyle.card, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(LedgerStyle.line))
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("连接 Mac")
        .accessibilityIdentifier("sync.open")
    }
}
