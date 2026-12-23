import Foundation
import XCTest

final class WebResourceTests: XCTestCase {
    func testEchoRecordKeepsExistingAppIdentity() throws {
        let bundle = Bundle.main
        XCTAssertEqual(bundle.bundleURL.lastPathComponent, "EchoRecord.app")
        XCTAssertEqual(bundle.executableURL?.lastPathComponent, "EchoRecord")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "EchoRecord")
        XCTAssertEqual(bundle.bundleIdentifier, "com.local.MacSMSLedger")
    }

    func testWebResourcesAreBundled() {
        let resources = [
            (name: "index", extension: "html"),
            (name: "styles", extension: "css"),
            (name: "app", extension: "js")
        ]

        for resource in resources {
            XCTAssertNotNil(
                Bundle.main.url(
                    forResource: resource.name,
                    withExtension: resource.extension,
                    subdirectory: "Web"
                ),
                "Missing bundled web resource: \(resource.name).\(resource.extension)"
            )
        }
    }

    func testWebUIUsesLedgerTimezoneAndShowsSpendingTrend() throws {
        let url = try XCTUnwrap(
            Bundle.main.url(forResource: "app", withExtension: "js", subdirectory: "Web")
        )
        let script = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(script.contains("Australia/Sydney"))
        XCTAssertTrue(script.contains("purchasedDate"))
        XCTAssertTrue(script.contains("previous-expense"))
        XCTAssertTrue(script.contains("ledgerDateOffset(-7)"))
        XCTAssertTrue(script.contains("merchant-breakdown"))
        XCTAssertTrue(script.contains("rememberMerchant"))
        XCTAssertTrue(script.contains("dashboard-month-select"))
        XCTAssertTrue(script.contains("/api/dashboard?month="))
    }

    func testWebUIKeepsScheduledBillsWithoutBudgetPlanning() throws {
        let scriptURL = try XCTUnwrap(
            Bundle.main.url(forResource: "app", withExtension: "js", subdirectory: "Web")
        )
        let htmlURL = try XCTUnwrap(
            Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
        )
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let html = try String(contentsOf: htmlURL, encoding: .utf8)

        XCTAssertFalse(script.contains("/api/budgets"))
        XCTAssertFalse(html.contains("预算"))
        XCTAssertTrue(script.contains("scheduledRemainingMinor"))
        XCTAssertTrue(script.contains("/api/scheduled-bills"))
        XCTAssertTrue(script.contains("/api/scheduled-bill-suggestions"))
        XCTAssertTrue(script.contains("/confirm"))
        XCTAssertTrue(script.contains("/dismiss"))
        XCTAssertTrue(script.contains("escapeHTML(item.merchantName)"))
        XCTAssertTrue(html.contains("待付固定账单"))
        XCTAssertTrue(html.contains("可能的重复账单"))
        XCTAssertTrue(script.contains("永久忽略"))
    }
}
