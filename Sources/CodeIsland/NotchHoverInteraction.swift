import Foundation

enum NotchHoverZone {
    case left
    case center
    case right
}

enum NotchHoverInteraction {
    static let expandDelay: TimeInterval = 0.5
    static let collapseDelay: TimeInterval = 0.5
    static let expandDelayRange: ClosedRange<TimeInterval> = 0.1...1.0
    static let expandDelayStep: TimeInterval = 0.05

    static func zone(at x: CGFloat, center: CGFloat, notchWidth: CGFloat) -> NotchHoverZone {
        let halfNotch = notchWidth / 2
        if x < center - halfNotch { return .left }
        if x >= center + halfNotch { return .right }
        return .center
    }

    static func expandDelay(forSetting raw: Double) -> TimeInterval {
        guard raw.isFinite else { return expandDelay }
        return min(max(raw, expandDelayRange.lowerBound), expandDelayRange.upperBound)
    }
}
