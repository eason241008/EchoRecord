import Foundation
import XCTest

final class WebResourceTests: XCTestCase {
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

    func testWebUIUsesLedgerTimezoneAndShowsBudgetMarker() throws {
        let url = try XCTUnwrap(
            Bundle.main.url(forResource: "app", withExtension: "js", subdirectory: "Web")
        )
        let script = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(script.contains("Australia/Sydney"))
        XCTAssertTrue(script.contains("purchasedDate"))
        XCTAssertTrue(script.contains("trend-budget-marker"))
        XCTAssertTrue(script.contains("ledgerDateOffset(-7)"))
        XCTAssertTrue(script.contains("merchant-breakdown"))
        XCTAssertTrue(script.contains("rememberMerchant"))
        XCTAssertTrue(script.contains("dashboard-month-select"))
        XCTAssertTrue(script.contains("/api/dashboard?month="))
    }

    func testWebUIExposesBudgetPlanningAndScheduledBillWorkflows() throws {
        let scriptURL = try XCTUnwrap(
            Bundle.main.url(forResource: "app", withExtension: "js", subdirectory: "Web")
        )
        let htmlURL = try XCTUnwrap(
            Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
        )
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let html = try String(contentsOf: htmlURL, encoding: .utf8)

        XCTAssertTrue(script.contains("monthlyMinor"))
        XCTAssertTrue(script.contains("rolloverEnabled"))
        XCTAssertTrue(script.contains("goalMinor"))
        XCTAssertTrue(script.contains("goalMonth"))
        XCTAssertTrue(script.contains("scheduledRemainingMinor"))
        XCTAssertTrue(script.contains("projectedMonthEndRemainingMinor"))
        XCTAssertTrue(script.contains("/api/scheduled-bills"))
        XCTAssertTrue(script.contains("/api/scheduled-bill-suggestions"))
        XCTAssertTrue(script.contains("/confirm"))
        XCTAssertTrue(script.contains("/dismiss"))
        XCTAssertTrue(script.contains("escapeHTML(item.merchantName)"))
        XCTAssertTrue(html.contains("预算计划用于安排支出，不代表银行账户中的真实余额"))
        XCTAssertTrue(html.contains("可能的重复账单"))
        XCTAssertTrue(script.contains("永久忽略"))
    }
}
