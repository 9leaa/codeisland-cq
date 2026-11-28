import AppKit

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    static let shared = StatusItemController()

    private static let intervals = [30, 60, 300, 900]
    private static let intervalKey = "cqMeterRefreshSeconds"

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var snapshots: [QuotaSnapshot] = []
    private var refreshTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var failed = false

    private var chinese: Bool { L10n.shared.effectiveLanguage.hasPrefix("zh") }

    private var refreshSeconds: Int {
        let current = UserDefaults.standard.integer(forKey: Self.intervalKey)
        return Self.intervals.contains(current) ? current : 300
    }

    func startObserving(refreshQuotas: Bool = true) {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.menuBarIcon()
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        item.button?.title = QuotaSnapshot.menuTitle(snapshots)
        item.button?.toolTip = chinese ? "5 小时剩余 · Codex、Claude、Gemini" : "5-hour remaining · Codex, Claude, Gemini"
        item.menu = menu
        menu.delegate = self
        statusItem = item
        rebuildMenu()
        if refreshQuotas {
            scheduleRefresh()
            refreshQuotasNow()
        }
    }

    private func scheduleRefresh() {
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: TimeInterval(refreshSeconds), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshQuotasNow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    @objc private func refreshQuotasNow() {
        guard refreshTask == nil else { return }
        refreshTask = Task {
            let result = await Task.detached(priority: .utility) { Result { try QuotaReader.read() } }.value
            switch result {
            case .success(let values):
                snapshots = values
                failed = false
            case .failure:
                snapshots = []
                failed = true
            }
            statusItem?.button?.title = QuotaSnapshot.menuTitle(snapshots)
            refreshTask = nil
            rebuildMenu()
        }
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let refresh = action(
            refreshTask != nil ? (chinese ? "正在刷新…" : "Refreshing…") : (chinese ? "刷新额度" : "Refresh quotas"),
            #selector(refreshQuotasNow)
        )
        refresh.isEnabled = refreshTask == nil
        menu.addItem(refresh)
        if failed {
            addLabel(chinese ? "额度服务暂不可用" : "Quota service unavailable")
        }

        for (id, name) in QuotaSnapshot.order {
            menu.addItem(.separator())
            let snapshot = snapshots.first { $0.provider == id }
            let heading = NSMenuItem(title: name + (snapshot?.plan.map { " · " + $0 } ?? ""), action: nil, keyEquivalent: "")
            heading.attributedTitle = NSAttributedString(string: heading.title, attributes: [
                .font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize),
            ])
            menu.addItem(heading)
            addWindow(chinese ? "5 小时" : "5 hours", snapshot?.shortWindow)
            addWindow(chinese ? "一周" : "Weekly", snapshot?.weeklyWindow)
            if let snapshot, snapshot.status != "ok", let message = snapshot.message {
                addLabel(message, indent: 1)
            }
            if id == "codex", let snapshot, snapshot.status == "ok" {
                let count = snapshot.resetCredits ?? (snapshot.resetCreditExpiresAt.isEmpty ? nil : snapshot.resetCreditExpiresAt.count)
                let quantity = count.map(String.init) ?? (chinese ? "未知" : "unknown")
                addLabel(chinese ? "重置卡 · \(quantity)" : "Reset cards · \(quantity)", indent: 1)
                for expiration in snapshot.resetCreditExpiresAt.compactMap(QuotaSnapshot.date).sorted() {
                    let date = expiration.formatted(date: .abbreviated, time: .shortened)
                    addLabel(chinese ? "到期 · \(date)" : "Expires · \(date)", indent: 2)
                }
            }
        }
        if let updated = snapshots.compactMap({ QuotaSnapshot.date($0.updatedAt) }).max() {
            menu.addItem(.separator())
            let time = updated.formatted(date: .omitted, time: .shortened)
            addLabel(chinese ? "更新于 \(time)" : "Updated at \(time)")
        }
        menu.addItem(.separator())
        let intervalItem = NSMenuItem(title: chinese ? "刷新间隔" : "Refresh interval", action: nil, keyEquivalent: "")
        let intervals = NSMenu()
        for seconds in Self.intervals {
            let title = seconds < 60
                ? (chinese ? "\(seconds) 秒" : "\(seconds) seconds")
                : (chinese ? "\(seconds / 60) 分钟" : "\(seconds / 60) minutes")
            let item = action(title, #selector(setRefreshInterval(_:)))
            item.tag = seconds
            item.state = seconds == refreshSeconds ? .on : .off
            intervals.addItem(item)
        }
        intervalItem.submenu = intervals
        menu.addItem(intervalItem)
        menu.addItem(action(L10n.shared["settings_ellipsis"], #selector(openSettings)))
        menu.addItem(action(L10n.shared["quit"], #selector(quitApp)))
    }

    private func addWindow(_ label: String, _ window: QuotaSnapshot.Window?) {
        let percentage = QuotaSnapshot.percentage(window?.remainingPercent)
        let time = QuotaSnapshot.date(window?.resetsAt)?.formatted(date: .abbreviated, time: .shortened)
        let reset = time.map { chinese ? " · \($0) 重置" : " · resets \($0)" } ?? ""
        addLabel("\(label) · \(percentage)\(reset)", indent: 1)
    }

    private func addLabel(_ title: String, indent: Int = 0) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.indentationLevel = indent
        item.isEnabled = false
        menu.addItem(item)
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func setRefreshInterval(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: Self.intervalKey)
        scheduleRefresh()
        rebuildMenu()
    }

    /// Menu-bar art is a *template* image by macOS convention (#313): alpha-only
    /// artwork that AppKit tints itself, so it tracks light/dark, the menu bar's
    /// own tint over a wallpaper, and the pressed/highlighted state. The
    /// full-colour app icon can do none of that and reads as a foreign sticker
    /// next to every system item.
    ///
    /// The mark is the island itself — a pill with the mascot's two eyes knocked
    /// out, which still resolves at 18pt where a scaled-down app icon turns to mush.
    static func menuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current else { return false }
            let pill = NSRect(x: 1.5, y: 5, width: 15, height: 8)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()

            ctx.saveGraphicsState()
            ctx.compositingOperation = .destinationOut
            let eye = CGFloat(2.6)
            for dx in [-3.7, 1.1] as [CGFloat] {
                NSBezierPath(ovalIn: NSRect(
                    x: pill.midX + dx,
                    y: pill.midY - eye / 2,
                    width: eye,
                    height: eye
                )).fill()
            }
            ctx.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func openSettings() {
        Task { @MainActor in
            SettingsWindowController.shared.show()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
