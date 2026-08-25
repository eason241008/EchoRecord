import Foundation

struct BankMessageParser: @unchecked Sendable {
    private let regex: NSRegularExpression

    init() {
        let pattern = #"您的信用卡\s*(\d{4})(?:\s*(VISA\s+Apple\s+Pay))?\s*于\s*(\d{4}年\d{1,2}月\d{1,2}日)\s*[，,]\s*在\s*(.+?)\s*消费\s*AUD\s*(\d+(?:\.\d{1,2})?)\s*元\s*[。.]?\s*【中国银行】"#
        self.regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    func parse(_ rawText: String) -> ParsedBankTransaction? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: fullRange), match.range == fullRange,
              let cardRange = Range(match.range(at: 1), in: text),
              let dateRange = Range(match.range(at: 3), in: text),
              let merchantRange = Range(match.range(at: 4), in: text),
              let amountRange = Range(match.range(at: 5), in: text)
        else { return nil }

        let dateText = String(text[dateRange])
        guard let purchasedAt = Self.dateFormatter.date(from: dateText),
              let amountMinor = Self.minorUnits(from: String(text[amountRange]))
        else { return nil }

        let merchant = String(text[merchantRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !merchant.isEmpty else { return nil }

        let paymentMethod = Range(match.range(at: 2), in: text).map {
            String(text[$0]).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        } ?? "信用卡"

        return ParsedBankTransaction(
            cardLast4: String(text[cardRange]),
            paymentMethod: paymentMethod,
            purchasedAt: purchasedAt,
            merchantRaw: merchant,
            amountMinor: amountMinor,
            currency: "AUD"
        )
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN_POSIX")
        formatter.timeZone = TimeZone(identifier: "Australia/Sydney")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private static func minorUnits(from text: String) -> Int64? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let dollars = Int64(parts[0]), dollars >= 0 else { return nil }
        var cents: Int64 = 0
        if parts.count == 2 {
            let fraction = String(parts[1])
            guard !fraction.isEmpty, fraction.count <= 2, let value = Int64(fraction) else { return nil }
            cents = fraction.count == 1 ? value * 10 : value
        }
        let (scaled, overflow1) = dollars.multipliedReportingOverflow(by: 100)
        let (total, overflow2) = scaled.addingReportingOverflow(cents)
        return overflow1 || overflow2 ? nil : total
    }
}
