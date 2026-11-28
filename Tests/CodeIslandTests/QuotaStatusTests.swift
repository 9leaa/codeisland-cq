import Foundation
import XCTest
@testable import CodeIsland

final class QuotaStatusTests: XCTestCase {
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
