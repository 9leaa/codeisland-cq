import Foundation
import XCTest
@testable import CodeIsland

final class ReadCompletionCardsTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    func testReadCardsExpireAfterOneMinuteAndUnreadCardsStay() {
        var cards = ReadCompletionCards()
        cards.finished("read")
        cards.finished("unread")
        XCTAssertTrue(cards.markRead("read", now: start))
        XCTAssertFalse(cards.markRead("read", now: start.addingTimeInterval(30)))
        let groups: [Set<String>] = [["read"], ["unread"]]
        XCTAssertEqual(cards.groupsToRemove(from: groups, now: start.addingTimeInterval(59)), [])
        XCTAssertEqual(cards.groupsToRemove(from: groups, now: start.addingTimeInterval(60)), [["read"]])
    }

    func testReadingSixthCardRemovesTheOldestReadCard() {
        var cards = ReadCompletionCards()
        let ids = (0..<6).map(String.init)
        for (index, id) in ids.enumerated() {
            cards.finished(id)
            cards.markRead(id, now: start.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(cards.groupsToRemove(from: ids.map { [$0] }, now: start.addingTimeInterval(10)), [["0"]])
    }

    func testUnseenNewTurnAndUnreadFamilyMemberKeepTheCard() {
        var cards = ReadCompletionCards()
        for id in ["parent", "child"] {
            cards.finished(id)
            cards.markRead(id, now: start)
        }
        cards.finished("child")
        XCTAssertEqual(cards.groupsToRemove(from: [["parent", "child"]], now: start.addingTimeInterval(70)), [])
        cards.retain { $0 == "child" }
        XCTAssertFalse(cards.markRead("parent", now: start))
    }
}
