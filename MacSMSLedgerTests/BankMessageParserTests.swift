import XCTest
@testable import MacSMSLedger

final class BankMessageParserTests: XCTestCase {
    func testParsesProvidedBankOfChinaMessageExactly() throws {
        let parser = BankMessageParser()
        let result = try XCTUnwrap(parser.parse("您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】"))

        XCTAssertEqual(result.cardLast4, "5333")
        XCTAssertEqual(result.paymentMethod, "VISA Apple Pay")
        XCTAssertEqual(result.merchantRaw, "McDona")
        XCTAssertEqual(result.amountMinor, 945)
        XCTAssertEqual(result.currency, "AUD")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        let components = calendar.dateComponents([.year, .month, .day], from: result.purchasedAt)
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 8)
        XCTAssertEqual(components.day, 13)
    }

    func testAcceptsSpacingAndPunctuationVariants() throws {
        let result = try XCTUnwrap(BankMessageParser().parse(
            "您的信用卡 5333 VISA   Apple Pay 于 2026年8月3日, 在 Cafe 99 消费 AUD 12.5 元。【中国银行】"
        ))
        XCTAssertEqual(result.amountMinor, 1_250)
        XCTAssertEqual(result.merchantRaw, "Cafe 99")
        XCTAssertEqual(result.paymentMethod, "VISA Apple Pay")
    }

    func testRejectsUnrelatedAndMalformedMessages() {
        let parser = BankMessageParser()
        XCTAssertNil(parser.parse("验证码 123456，请勿泄露"))
        XCTAssertNil(parser.parse("您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费USD9.45元。【中国银行】"))
        XCTAssertNil(parser.parse("您的信用卡5333VISA Apple Pay于2026年08月13日，在消费AUD9.45元。【中国银行】"))
        XCTAssertNil(parser.parse("您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.999元。【中国银行】"))
    }
}
