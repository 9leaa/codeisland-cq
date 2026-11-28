import AppKit
import SwiftUI

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    static let shared = StatusItemController()

    private static let intervals = [30, 60, 300, 900]
    private static let intervalKey = "cqMeterRefreshSeconds"

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private let popover = NSPopover()
    private var snapshots: [QuotaSnapshot] = []
    private var refreshTask: Task<Void, Never>?
    private var refreshTimer: Timer?

    private var chinese: Bool { L10n.shared.effectiveLanguage.hasPrefix("zh") }

    private var refreshSeconds: Int {
        let current = UserDefaults.standard.integer(forKey: Self.intervalKey)
        return Self.intervals.contains(current) ? current : 300
    }

    func startObserving(refreshQuotas: Bool = true) {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        item.button?.title = QuotaSnapshot.menuTitle(snapshots)
        item.button?.toolTip = chinese
            ? "5 小时剩余 · Codex、Claude、Antigravity\n右键打开刷新与设置"
            : "5-hour remaining · Codex, Claude, Antigravity\nRight-click for refresh and settings"
        item.button?.target = self
        item.button?.action = #selector(statusItemPressed(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        statusItem = item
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
            case .failure:
                snapshots = []
            }
            statusItem?.button?.title = QuotaSnapshot.menuTitle(snapshots)
            refreshTask = nil
            if popover.isShown { updatePopover() }
        }
    }

    @objc private func statusItemPressed(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            rebuildMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            updatePopover()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    private func updatePopover() {
        let view = QuotaPopoverView(snapshots: snapshots, chinese: chinese)
        let hosting: NSHostingController<QuotaPopoverView>
        if let existing = popover.contentViewController as? NSHostingController<QuotaPopoverView> {
            hosting = existing
            hosting.rootView = view
        } else {
            hosting = NSHostingController(rootView: view)
            popover.contentViewController = hosting
        }
        popover.contentSize = hosting.sizeThatFits(in: NSSize(width: QuotaPopoverView.width, height: 600))
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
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

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func setRefreshInterval(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: Self.intervalKey)
        scheduleRefresh()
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
