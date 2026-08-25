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
}
