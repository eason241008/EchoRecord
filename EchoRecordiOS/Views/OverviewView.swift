import SwiftUI

private struct MonthTotal: Identifiable {
    let id: Date
    let amount: Int64
    let count: Int

    var label: String {
        "\(LedgerClock.calendar.component(.month, from: id))月"
    }
}

private struct CategorySpending: Identifiable {
    let id: String
    let amount: Int64
    let purchases: [LedgerTransaction]
}

private struct Overview {
    let months: [Date]
    let trend: [MonthTotal]
    let groups: [CategorySpending]
    let current: MonthTotal
    let previous: MonthTotal

    static func month(_ date: Date) -> Date {
        LedgerClock.calendar.dateInterval(of: .month, for: date)!.start
    }

    static func label(_ date: Date) -> String {
        let parts = LedgerClock.calendar.dateComponents([.year, .month], from: date)
        return "\(parts.year!) 年 \(parts.month!) 月"
    }

    init(transactions: [LedgerTransaction], selected: Date) {
        let spending = Dictionary(grouping: transactions.filter { $0.kind == .purchase }) {
            Self.month($0.purchasedAt)
        }
        let points = (-5...0).map { offset in
            let date = LedgerClock.calendar.date(byAdding: .month, value: offset, to: selected)!
            let items = spending[date] ?? []
            return MonthTotal(id: date, amount: items.reduce(0) { $0 + $1.amountMinor }, count: items.count)
        }
        months = Set(spending.keys).union([Self.month(.now), selected]).sorted(by: >)
        trend = points
        current = points[5]
        previous = points[4]
        groups = Dictionary(grouping: spending[selected] ?? []) { $0.categoryName ?? "未分类" }
            .map { entry in
                CategorySpending(
                    id: entry.key, amount: entry.value.reduce(0) { $0 + $1.amountMinor },
                    purchases: entry.value)
            }
            .sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
}

struct OverviewView: View {
    @EnvironmentObject private var store: MobileStore
    @State private var selected: Date?
    let add: () -> Void

    var body: some View {
        let month = selected ?? Overview.month(.now)
        let stats = Overview(transactions: store.confirmed, selected: month)
        PageHeading(title: "支出概览") {
            Menu {
                ForEach(stats.months, id: \.self) { value in
                    Button {
                        selected = value
                    } label: {
                        if value == month {
                            Label(Overview.label(value), systemImage: "checkmark")
                        } else {
                            Text(Overview.label(value))
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(Overview.label(month))
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(LedgerStyle.muted)
                .frame(minHeight: 44)
            }
            .accessibilityLabel("选择月份")
            .accessibilityValue(Overview.label(month))
        }

        VStack(alignment: .leading, spacing: 3) {
            Text("已确认支出 · \(stats.current.count) 笔")
                .font(.footnote).foregroundStyle(LedgerStyle.muted)
            Text(currencyText(stats.current.amount))
                .font(.system(.largeTitle).weight(.bold))
                .lineLimit(1).minimumScaleFactor(0.55)
                .monospacedDigit()
        }

        VStack(spacing: 12) {
            SpendingChart(stats: stats).id(month)
            let average =
                stats.current.count > 0
                ? currencyText(Int64((Double(stats.current.amount) / Double(stats.current.count)).rounded()))
                : "—"
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    metric("上月支出", currencyText(stats.previous.amount))
                    metric("平均每笔", average)
                }
                VStack(spacing: 10) {
                    metric("上月支出", currencyText(stats.previous.amount))
                    metric("平均每笔", average)
                }
            }
        }

        if stats.groups.isEmpty {
            VStack(spacing: 12) {
                Text("本月暂无已确认支出").foregroundStyle(LedgerStyle.muted)
                Button(action: add) { Label("手动记账", systemImage: "plus") }
                    .buttonStyle(LedgerButton())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else {
            HStack {
                Text("分类支出").font(.headline)
                Spacer()
                Text("金额 / 占比").font(.caption).foregroundStyle(LedgerStyle.muted)
            }
            ForEach(Array(stats.groups.enumerated()), id: \.element.id) { index, group in
                SpendingRow(
                    group: group, total: stats.current.amount,
                    color: LedgerStyle.series[index % LedgerStyle.series.count])
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.footnote).foregroundStyle(LedgerStyle.muted)
            Text(value).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
        }
        .ledgerCard()
    }
}

private struct SpendingChart: View {
    let stats: Overview
    @State private var inspected: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("近六个月支出").font(.subheadline.bold())
                Spacer()
                if stats.previous.amount > 0 {
                    let delta = stats.current.amount - stats.previous.amount
                    let rate = abs(Double(delta) / Double(stats.previous.amount))
                    let sign = delta > 0 ? "↑" : "↓"
                    Text(delta == 0 ? "与上月持平" : "较上月 \(sign) \(rate.formatted(.percent.precision(.fractionLength(1))))")
                        .font(.caption).foregroundStyle(delta < 0 ? LedgerStyle.positive : LedgerStyle.muted)
                }
            }

            let maximum = max(1, stats.trend.map(\.amount).max() ?? 0)
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(stats.trend) { point in
                    let highlight = (inspected ?? stats.current.id) == point.id
                    Button {
                        inspected = inspected == point.id ? nil : point.id
                    } label: {
                        VStack(spacing: 7) {
                            UnevenRoundedRectangle(
                                topLeadingRadius: 7, bottomLeadingRadius: 2,
                                bottomTrailingRadius: 2, topTrailingRadius: 7
                            )
                            .fill(highlight ? LedgerStyle.accent : LedgerStyle.bar)
                            .frame(height: max(3, CGFloat(point.amount) / CGFloat(maximum) * 92))
                            .frame(maxWidth: .infinity, minHeight: 92, alignment: .bottom)
                            Text(point.label).font(.caption2.bold())
                                .foregroundStyle(highlight ? LedgerStyle.accent : LedgerStyle.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Overview.label(point.id))
                    .accessibilityValue("\(currencyText(point.amount))，\(point.count) 笔")
                }
            }
            if let point = stats.trend.first(where: { $0.id == inspected }) {
                Text("\(Overview.label(point.id)) · \(currencyText(point.amount)) · \(point.count) 笔")
                    .font(.footnote.weight(.medium)).foregroundStyle(LedgerStyle.accent)
            }
        }
        .ledgerCard()
    }
}

private struct SpendingRow: View {
    let group: CategorySpending
    let total: Int64
    let color: Color
    @State private var expanded = false

    var body: some View {
        let share = total > 0 ? Double(group.amount) / Double(total) : 0
        VStack(alignment: .leading, spacing: 9) {
            Button {
                expanded.toggle()
            } label: {
                VStack(spacing: 9) {
                    HStack(spacing: 7) {
                        Circle().fill(color).frame(width: 8, height: 8)
                        Text(group.id)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption2).foregroundStyle(LedgerStyle.muted)
                        Spacer(minLength: 0)
                        Text(currencyText(group.amount))
                        Text(share.formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption).foregroundStyle(LedgerStyle.muted)
                            .frame(minWidth: 35, alignment: .trailing)
                    }
                    .font(.subheadline.weight(.semibold))
                    GeometryReader { proxy in
                        Capsule().fill(LedgerStyle.line)
                            .overlay(alignment: .leading) {
                                Capsule().fill(color).frame(width: proxy.size.width * share)
                            }
                    }
                    .frame(height: 5)
                }
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                let merchants = Dictionary(grouping: group.purchases, by: \.merchantNormalized)
                ForEach(merchants.keys.sorted(), id: \.self) { name in
                    let purchases = merchants[name] ?? []
                    HStack {
                        Text(name)
                        Text("\(purchases.count) 笔")
                        Spacer()
                        Text(currencyText(purchases.reduce(0) { $0 + $1.amountMinor }))
                    }
                    .font(.footnote).foregroundStyle(LedgerStyle.muted)
                }
            }
        }
    }
}
