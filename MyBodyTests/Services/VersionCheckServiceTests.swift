import Foundation
import XCTest
@testable import MyBody

final class VersionCheckServiceTests: XCTestCase {

    func test_isVersion_comparisons() {
        XCTAssertTrue(VersionCheckService.isVersion("1.2.0", newerThan: "1.1.11"))
        XCTAssertFalse(VersionCheckService.isVersion("1.1.11", newerThan: "1.2.0"))
        XCTAssertFalse(VersionCheckService.isVersion("1.2.0", newerThan: "1.2.0"))
        XCTAssertTrue(VersionCheckService.isVersion("1.2", newerThan: "1.1.9"))
        XCTAssertTrue(VersionCheckService.isVersion("1.2.0.1", newerThan: "1.2.0"))
        XCTAssertFalse(VersionCheckService.isVersion("1.2.0", newerThan: "1.2.0.1"))
    }

    func test_parse_lookup_with_results() throws {
        let json = """
        {
            "resultCount": 1,
            "results": [
                {"version": "2.3.4", "trackViewUrl": "https://apps.apple.com/app/id1234567890"}
            ]
        }
        """

        let data = Data(json.utf8)
        let info = try VersionCheckService.parseLookup(data: data)

        XCTAssertEqual(info.latestVersion, "2.3.4")
        XCTAssertEqual(info.storeURL.absoluteString, "https://apps.apple.com/app/id1234567890")
    }

    func test_parse_lookup_empty_results_throws() throws {
        let json = "{" + "\"resultCount\": 0, \"results\": [] }"
        let data = Data(json.utf8)

        XCTAssertThrowsError(try VersionCheckService.parseLookup(data: data))
    }
}
