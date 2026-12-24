import Foundation

#if os(macOS)
    @testable import MacSMSLedger
#endif

enum LedgerClock {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }()

    static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    // Parse cents directly so decimal rounding never changes the entered amount.
    static func amount(_ text: String) -> Int64? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let parts = input.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts[0].count <= 9,
            parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
            let units = Int64(parts[0].isEmpty ? "0" : String(parts[0]))
        else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2, let cents = Int64((fraction + "00").prefix(2)) else { return nil }
        let value = units * 100 + cents
        return value > 0 ? value : nil
    }
}

struct ManualEntry: Codable, Identifiable {
    let id: String
    let merchant: String
    let amountMinor: Int64
    let purchasedDate: String
    let categoryID: Int64?
    let note: String?

    func transaction(categories: [LedgerCategory]) -> LedgerTransaction {
        let parts = purchasedDate.split(separator: "-").compactMap { Int($0) }
        let date =
            parts.count == 3
            ? LedgerClock.calendar.date(
                from: DateComponents(
                    year: parts[0], month: parts[1], day: parts[2], hour: 12
                )) : nil
        let purchase = date ?? .distantPast
        return LedgerTransaction(
            id: id, sourceGUID: nil, state: .confirmed, kind: .purchase, cardLast4: nil,
            paymentMethod: "手动", purchasedAt: purchase, merchantRaw: merchant, merchantNormalized: merchant,
            amountMinor: amountMinor, currency: "AUD", categoryID: categoryID,
            categoryName: categories.first { $0.id == categoryID }?.name, note: note,
            createdAt: purchase, updatedAt: purchase
        )
    }
}

struct MobileSnapshot: Codable {
    let categories: [LedgerCategory]
    let confirmed: [LedgerTransaction]
    let pending: [LedgerTransaction]
}

@MainActor
protocol LedgerRemote: AnyObject {
    var address: String { get }
    func login(pin: String) async throws
    func info() async throws -> String
    func upload(_ entry: ManualEntry, ledgerID: String) async throws
    func snapshot() async throws -> MobileSnapshot
    func confirm(id: String, merchant: String, categoryID: Int64?) async throws
    func ignore(id: String) async throws
    func logout() async
}
