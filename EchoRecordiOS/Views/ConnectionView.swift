import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject private var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var pin = ""
    @State private var disconnecting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("同步状态") {
                        if store.isSyncing {
                            ProgressView()
                        } else {
                            Text(store.isConnected ? "已连接" : "离线")
                                .foregroundStyle(store.isConnected ? LedgerStyle.positive : LedgerStyle.muted)
                        }
                    }
                    if let lastSync = store.lastSync {
                        LabeledContent("上次同步") {
                            Text(lastSync, format: .dateTime.month().day().hour().minute())
                        }
                    }
                    if !store.queuedIDs.isEmpty {
                        LabeledContent("本机待上传", value: "\(store.queuedIDs.count) 笔")
                    }
                    if !store.address.isEmpty {
                        Button("立即同步") { Task { await store.sync() } }
                            .disabled(store.isSyncing)
                    }
                    if let issue = store.errorMessage {
                        Text(issue).font(.footnote).foregroundStyle(LedgerStyle.danger)
                    }
                }
                .listRowBackground(LedgerStyle.card)

                Section {
                    TextField("账本地址", text: $address, prompt: Text("http://Mac.local:8787"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("sync.address")
                    SecureField("6 位 PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("sync.pin")
                    Button("连接并同步") {
                        Task {
                            let success = await store.connect(address: address, pin: pin)
                            pin = ""
                            if success { dismiss() }
                        }
                    }
                    .disabled(store.isSyncing || address.isEmpty || pin.count != 6)
                    .accessibilityIdentifier("sync.connect")
                } header: {
                    Text("Mac 账本")
                } footer: {
                    Text("在 Mac 菜单栏打开 EchoRecord，从「设置与更多」复制账本地址，点「显示」查看网页 PIN。\n\n同步使用未加密的 HTTP，请仅在自己的热点或可信私有网络下连接。")
                }
                .listRowBackground(LedgerStyle.card)

                if !store.address.isEmpty || store.lastSync != nil {
                    Section {
                        Button("断开并清除缓存", role: .destructive) { disconnecting = true }
                            .disabled(store.isSyncing || !store.queuedIDs.isEmpty)
                    } footer: {
                        if !store.queuedIDs.isEmpty {
                            Text("请先上传或移除本机待上传的记录。")
                        }
                    }
                    .listRowBackground(LedgerStyle.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(LedgerStyle.paper)
            .navigationTitle("连接 Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { address = store.address }
            .alert("断开并清除缓存？", isPresented: $disconnecting) {
                Button("断开并清除", role: .destructive) {
                    Task {
                        await store.disconnect()
                        address = store.address
                        pin = ""
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅清除此 iPhone 上的账本缓存和连接信息，Mac 上的账本不会改变。")
            }
        }
    }
}
