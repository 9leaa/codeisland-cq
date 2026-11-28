import Foundation

struct QuotaSnapshot: Decodable, Sendable {
    struct Window: Decodable, Sendable {
        let remainingPercent: Double
        let resetsAt: String?
    }

    let provider: String
    let plan: String?
    let shortWindow: Window?
    let weeklyWindow: Window?
    let resetCredits: Int?
    let resetCreditExpiresAt: [String]
    let updatedAt: String
    let status: String
    let message: String?

    static let order = [("codex", "Codex"), ("claude", "Claude"), ("gemini", "Antigravity")]

    var resetCardSummary: (total: Int, expirations: [Date])? {
        let dates = resetCreditExpiresAt.compactMap(Self.date).sorted()
        guard let total = resetCredits ?? (dates.isEmpty ? nil : dates.count), total >= 0 else { return nil }
        return (total, Array(dates.prefix(min(3, total))))
    }

    static func menuTitle(_ snapshots: [Self]) -> String {
        order.map { id, _ in
            let snapshot = snapshots.first { $0.provider == id && $0.status == "ok" }
            return percentage(snapshot?.shortWindow?.remainingPercent)
        }.joined(separator: "·")
    }

    static func percentage(_ value: Double?) -> String {
        guard let value, (0...100).contains(value) else { return "--%" }
        return "\(Int(value.rounded()))%"
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: value) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: value)
    }
}

enum QuotaReader {
    private enum ReadError: Error { case helperMissing, helperFailed }

    static func read() throws -> [QuotaSnapshot] {
        let helper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/cq-meter-quota")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw ReadError.helperMissing
        }
        let process = Process()
        let output = Pipe()
        process.executableURL = helper
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 25, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ReadError.helperFailed }
        return try JSONDecoder().decode([QuotaSnapshot].self, from: data)
    }
}
