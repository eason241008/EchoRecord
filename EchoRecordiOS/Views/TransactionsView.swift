import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: MobileStore
    @State private var deleting: LedgerTransaction?
    let add: () -> Void

    var body: some View {
        PageHeading(title: "交易流水") {
            Button(action: add) { Label("手动记账", systemImage: "plus") }
                .buttonStyle(LedgerButton())
                .accessibilityIdentifier("manual.add")
        }

        if store.confirmed.isEmpty {
            ContentUnavailableView(
                "还没有流水", systemImage: "list.bullet.rectangle",
                description: Text("可以先记一笔，连接 Mac 后自动同步。"))
        } else {
            LazyVStack(spacing: 10) {
                ForEach(store.confirmed) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        TransactionSummary(item: item)
                        if let note = item.note, !note.isEmpty {
                            Text(note).font(.footnote).foregroundStyle(LedgerStyle.muted)
                        }
                        if store.queuedIDs.contains(item.id) {
                            HStack {
                                Label("待上传", systemImage: "arrow.up.circle")
                                    .foregroundStyle(LedgerStyle.accent)
                                Spacer()
                                Button("移除", role: .destructive) { deleting = item }
                                    .disabled(store.isSyncing)
                            }
                            .font(.subheadline)
                        }
                    }
                    .ledgerCard()
                }
            }
            .alert(
                "移除本机记录？",
                isPresented: Binding(
                    get: { deleting != nil }, set: { if !$0 { deleting = nil } }
                ), presenting: deleting
            ) { item in
                Button("移除", role: .destructive) {
                    do { try store.discardQueued(id: item.id) } catch {
                        store.errorMessage = error.localizedDescription
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text("\(item.merchantNormalized) · \(currencyText(item.amountMinor))\n移除后将停止上传，已传至 Mac 的记录无法在这里撤回。")
            }
        }
    }
}

private struct TransactionSummary: View {
    let item: LedgerTransaction

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.merchantNormalized).font(.headline)
                Spacer()
                Text(currencyText(item.amountMinor)).font(.headline).monospacedDigit()
                    .layoutPriority(1)
            }
            let source = item.sourceGUID == nil ? "手动" : "短信"
            Text("\(LedgerClock.day(item.purchasedAt)) · \(item.categoryName ?? "未分类") · \(source)")
                .font(.footnote).foregroundStyle(LedgerStyle.muted)
        }
    }
}

struct PendingView: View {
    @EnvironmentObject private var store: MobileStore
    let connect: () -> Void

    var body: some View {
        PageHeading(title: "待确认交易") { EmptyView() }
        if !store.isConnected {
            Button(action: connect) {
                Label("连接 Mac 后可确认或忽略交易", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline)
            }
        }
        if store.pending.isEmpty {
            ContentUnavailableView(
                "暂无待确认交易", systemImage: "tray",
                description: Text("Mac 识别的消费短信会在同步后显示在这里。"))
        } else {
            LazyVStack(spacing: 12) {
                ForEach(store.pending) { item in
                    PendingCard(item: item)
                }
            }
        }
    }
}

private struct PendingCard: View {
    @EnvironmentObject private var store: MobileStore
    let item: LedgerTransaction
    @State private var merchant: String
    @State private var categoryID: Int64?
    @State private var ignoring = false
    @State private var submitting = false

    init(item: LedgerTransaction) {
        self.item = item
        _merchant = State(initialValue: item.merchantNormalized)
        _categoryID = State(initialValue: item.categoryID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let trimmed = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            HStack {
                TextField("商户", text: $merchant).font(.headline)
                    .submitLabel(.done)
                Text(currencyText(item.amountMinor)).font(.headline)
            }
            Text(
                [LedgerClock.day(item.purchasedAt), item.cardLast4.map { "尾号 \($0)" }, item.paymentMethod]
                    .compactMap { $0 }.joined(separator: " · ")
            )
            .font(.footnote).foregroundStyle(LedgerStyle.muted)
            if trimmed != item.merchantRaw {
                Text("原商户 · \(item.merchantRaw)").font(.footnote).foregroundStyle(LedgerStyle.muted)
            }
            HStack {
                CategoryPicker(categoryID: $categoryID).labelsHidden()
                Spacer()
                Button("忽略") { ignoring = true }.foregroundStyle(LedgerStyle.muted)
                Button("确认") {
                    submitting = true
                    Task {
                        _ = await store.confirm(item, merchant: trimmed, categoryID: categoryID)
                        submitting = false
                    }
                }
                .buttonStyle(LedgerButton())
                .disabled(trimmed.isEmpty || trimmed.count > 120)
            }
            .disabled(!store.isConnected || store.isSyncing || submitting)
            .opacity(store.isConnected && !submitting ? 1 : 0.55)
        }
        .ledgerCard()
        .alert("忽略这笔交易？", isPresented: $ignoring) {
            Button("忽略", role: .destructive) {
                submitting = true
                Task {
                    _ = await store.ignore(item)
                    submitting = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("忽略后，这笔交易不会计入流水。")
        }
    }
}

private struct CategoryPicker: View {
    @EnvironmentObject private var store: MobileStore
    @Binding var categoryID: Int64?

    var body: some View {
        Picker("分类", selection: $categoryID) {
            Text("未分类").tag(Int64?.none)
            ForEach(store.categories) { category in
                Text(category.name).tag(Optional(category.id))
            }
        }
        .pickerStyle(.menu)
    }
}

struct ManualEntryView: View {
    @EnvironmentObject private var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var merchant = ""
    @State private var amount = ""
    @State private var date = Date()
    @State private var categoryID: Int64?
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("商户", text: $merchant).accessibilityIdentifier("manual.merchant")
                    TextField("金额（AUD）", text: $amount).keyboardType(.decimalPad)
                        .accessibilityIdentifier("manual.amount")
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    CategoryPicker(categoryID: $categoryID)
                    TextField("备注", text: $note, axis: .vertical).lineLimit(1...4)
                } footer: {
                    if !store.isConnected {
                        Text("先保存在 iPhone，连接 Mac 后自动上传。")
                    }
                }
                .listRowBackground(LedgerStyle.card)
                if let error { Text(error).foregroundStyle(LedgerStyle.danger) }
            }
            .scrollContentBackground(.hidden)
            .background(LedgerStyle.paper)
            .navigationTitle("手动记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).accessibilityIdentifier("manual.save")
                }
            }
        }
    }

    private func save() {
        let name = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let memo = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(name.count) else {
            error = "请输入 1 至 120 个字符的商户名"
            return
        }
        guard let minor = LedgerClock.amount(amount) else {
            error = "请输入大于零的金额，最多两位小数"
            return
        }
        guard memo.count <= 300 else {
            error = "备注最多 300 个字符"
            return
        }
        do {
            try store.add(
                merchant: name, amountMinor: minor, date: date,
                categoryID: categoryID, note: memo.isEmpty ? nil : memo)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
