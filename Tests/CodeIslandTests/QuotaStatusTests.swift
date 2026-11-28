import Foundation
import XCTest
@testable import CodeIsland

final class QuotaStatusTests: XCTestCase {
    func testResetCardSummaryKeepsTotalAndOnlyTheFirstThreeExpirations() throws {
        let data = Data("""
        {
          "provider":"codex","resetCredits":5,
          "resetCreditExpiresAt":[
            "2026-12-20T00:00:00Z","2026-12-14T00:00:00Z","2026-12-10T00:00:00Z",
            "2026-12-18T00:00:00Z","2026-12-22T00:00:00Z"
          ],
          "updatedAt":"2026-11-27T22:00:00Z","status":"ok"
        }
        """.utf8)
        let summary = try XCTUnwrap(JSONDecoder().decode(QuotaSnapshot.self, from: data).resetCardSummary)
        XCTAssertEqual(summary.total, 5)
        XCTAssertEqual(summary.expirations, [
            "2026-12-10T00:00:00Z", "2026-12-14T00:00:00Z", "2026-12-18T00:00:00Z",
        ].compactMap(QuotaSnapshot.date))
    }

    func testMenuUsesFiveHourWindowsInFixedProviderOrder() throws {
        let data = Data("""
        [
          {"provider":"gemini","shortWindow":{"remainingPercent":37.6},"weeklyWindow":{"remainingPercent":90},"resetCreditExpiresAt":[],"updatedAt":"2026-11-27T22:00:00Z","status":"ok"},
          {"provider":"codex","shortWindow":{"remainingPercent":0},"resetCreditExpiresAt":[],"updatedAt":"2026-11-27T22:00:00Z","status":"ok"},
          {"provider":"claude","weeklyWindow":{"remainingPercent":99},"resetCreditExpiresAt":[],"updatedAt":"2026-11-27T22:00:00Z","status":"ok"}
        ]
        """.utf8)
        let values = try JSONDecoder().decode([QuotaSnapshot].self, from: data)
        XCTAssertEqual(QuotaSnapshot.menuTitle(values), "0%·--%·38%")
        XCTAssertNotNil(QuotaSnapshot.date("2026-11-27T22:00:00.123Z"))
        XCTAssertNotNil(QuotaSnapshot.date("2026-11-27T22:00:00Z"))
    }
}
