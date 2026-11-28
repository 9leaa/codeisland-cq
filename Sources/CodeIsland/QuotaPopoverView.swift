import SwiftUI

struct QuotaPopoverView: View {
    static let width: CGFloat = 470

    let snapshots: [QuotaSnapshot]
    let chinese: Bool

    private let nameWidth: CGFloat = 126
    private let secondary = Color(red: 0.73, green: 0.76, blue: 0.82)
    private let divider = Color.white.opacity(0.15)

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 0) {
                Text(chinese ? "额度详情" : "Quota details")
                    .font(.system(size: 20, weight: .semibold))
                    .padding(.bottom, 12)
                    .accessibilityAddTraits(.isHeader)

                rule
                HStack(spacing: 16) {
                    Color.clear.frame(width: nameWidth, height: 1).accessibilityHidden(true)
                    columnTitle(chinese ? "5 小时剩余" : "5-hour remaining")
                    columnTitle(chinese ? "周额度剩余" : "Weekly remaining")
                }
                .padding(.vertical, 8)

                ForEach(QuotaSnapshot.order, id: \.0) { id, name in
                    rule
                    row(id: id, name: name, now: context.date)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Color.white)
        .background {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.16, blue: 0.21), Color(red: 0.10, green: 0.12, blue: 0.17)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .environment(\.colorScheme, .dark)
    }

    private var rule: some View {
        Rectangle().fill(divider).frame(height: 1).accessibilityHidden(true)
    }

    private func columnTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(id: String, name: String, now: Date) -> some View {
        let snapshot = snapshots.first { $0.provider == id }
        let available = snapshot?.status == "ok" ? snapshot : nil
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 17, weight: .semibold))
                if id == "gemini" {
                    Text(chinese ? "反重力" : "Antigravity")
                        .font(.system(size: 11))
                        .foregroundStyle(secondary)
                }
                if id == "codex", let cards = available?.resetCardSummary {
                    Text(chinese ? "重置卡 \(cards.total) 张" : "Reset cards: \(cards.total)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondary)
                    ForEach(Array(cards.expirations.enumerated()), id: \.offset) { _, date in
                        Text(expirationLabel(date))
                            .font(.system(size: 10))
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: nameWidth, alignment: .leading)

            quotaCell(available?.shortWindow, now: now, period: chinese ? "5 小时" : "5-hour quota")
            quotaCell(available?.weeklyWindow, now: now, period: chinese ? "周额度" : "Weekly quota")
        }
        .padding(.vertical, 11)
        .help(snapshot?.status != "ok" ? snapshot?.message ?? "" : "")
    }

    private func quotaCell(_ window: QuotaSnapshot.Window?, now: Date, period: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let window, (0...100).contains(window.remainingPercent) {
                let reset = QuotaSnapshot.date(window.resetsAt)
                Text(QuotaSnapshot.percentage(window.remainingPercent))
                    .font(.system(size: 23, weight: .semibold))
                    .monospacedDigit()
                ProgressView(value: window.remainingPercent, total: 100)
                    .progressViewStyle(QuotaBarStyle(color: window.remainingPercent <= 20
                          ? Color(red: 1, green: 0.73, blue: 0.33)
                          : Color(red: 0.39, green: 0.68, blue: 0.98)))
                    .accessibilityHidden(true)
                if let reset {
                    Text(resetLabel(reset, now: now))
                        .font(.system(size: 10))
                        .foregroundStyle(secondary)
                        .help(reset.formatted(date: .abbreviated, time: .shortened))
                }
            } else {
                Text(chinese ? "未读取" : "Unavailable")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(period))
    }

    private func resetLabel(_ reset: Date, now: Date) -> String {
        let seconds = reset.timeIntervalSince(now)
        if seconds <= 0 { return chinese ? "等待刷新" : "Awaiting refresh" }
        if seconds < 60 { return chinese ? "不到 1 分钟后重置" : "Resets in under 1 min" }
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: chinese ? "zh_Hans" : "en")
        formatter.calendar = calendar
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = chinese ? .full : .abbreviated
        let duration = formatter.string(from: seconds) ?? ""
        return chinese ? "\(duration)后重置" : "Resets in \(duration)"
    }

    private func expirationLabel(_ date: Date) -> String {
        let style = Date.FormatStyle()
            .month(.abbreviated).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            .locale(Locale(identifier: chinese ? "zh_Hans" : "en"))
        let value = date.formatted(style)
        return chinese ? "\(value) 到期" : "Expires \(value)"
    }
}

private struct QuotaBarStyle: ProgressViewStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            Capsule().fill(Color.white.opacity(0.17))
                .overlay(alignment: .leading) {
                    Capsule().fill(color)
                        .frame(width: geometry.size.width * (configuration.fractionCompleted ?? 0))
                }
        }
        .frame(height: 4)
    }
}
