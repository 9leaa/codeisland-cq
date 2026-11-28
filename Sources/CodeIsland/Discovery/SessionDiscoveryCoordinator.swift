import Foundation
import CoreServices
import os.log
import CodeIslandCore

private let log = Logger(subsystem: "com.codeisland", category: "AppState")

struct DiscoveryWatchRoot: Sendable {
    let source: String
    let path: String
}

enum DiscoveryScanScope: Equatable, Sendable {
    case all
    case sources(Set<String>)

    func merging(_ other: Self) -> Self {
        switch (self, other) {
        case let (.sources(lhs), .sources(rhs)): return .sources(lhs.union(rhs))
        default: return .all
        }
    }

    static func forEvents(paths: [String], flags: [FSEventStreamEventFlags], roots: [DiscoveryWatchRoot]) -> Self {
        let rescanFlags = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagEventIdsWrapped
        )
        if flags.contains(where: { $0 & rescanFlags != 0 }) { return .all }

        var sources: Set<String> = []
        for path in paths {
            let matches = roots.filter { path == $0.path || path.hasPrefix($0.path + "/") }
            guard !matches.isEmpty else { return .all }
            sources.formUnion(matches.map(\.source))
        }
        return sources.isEmpty ? .all : .sources(sources)
    }
}

/// FSEventStream context target. Callbacks hold an unretained pointer to this
/// box (not the coordinator), and reach the owner only through `weak`, so
/// queued main-queue deliveries stay safe if the coordinator tears down off
/// the main actor.
private final class ProjectsWatcherBox: @unchecked Sendable {
    weak var coordinator: SessionDiscoveryCoordinator?
    private let roots: [DiscoveryWatchRoot]
    private let lock = NSLock()
    private var cancelled = false

    init(roots: [DiscoveryWatchRoot]) {
        self.roots = roots
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func handleChange(paths: [String], flags: [FSEventStreamEventFlags]) {
        lock.lock()
        let isCancelled = cancelled
        lock.unlock()
        guard !isCancelled else { return }
        coordinator?.handleProjectsDirChange(DiscoveryScanScope.forEvents(paths: paths, flags: flags, roots: roots))
    }
}

/// Runs session discovery for AppState: the FSEvents watcher on the agents'
/// session stores, the scans it triggers, and the low-frequency Codex Desktop
/// poll the cleanup tick asks for. Scans run off the main actor (they read
/// every process and the stores under ~); each scan's sessions are handed to
/// `onDiscovered` on the main actor, where AppState integrates them.
@MainActor
final class SessionDiscoveryCoordinator {
    /// What discovery reads, injectable for tests. The live scanners read the
    /// machine: every process and the agents' session stores under ~, and
    /// each session a scan returns gets a process monitor — and the orphan
    /// reaper — on one of the user's real CLIs. A test process reads nothing
    /// (`inert`) unless a test installs a scanner.
    struct Scanners: Sendable {
        /// Scan all enabled sources or just the sources whose stores changed.
        var sessions: @Sendable (DiscoveryScanScope) -> [DiscoveredSession]
        /// Codex Desktop threads from Codex's state database.
        var codexDesktopSessions: @Sendable () -> [DiscoveredSession]
        /// The Cursor Agent Task index: a walk of `~/.cursor/projects`.
        var cursorSubagentIndex: @Sendable () -> CursorSubagentTranscriptIndex
        /// The session stores the watcher follows (none: no watcher).
        var watchRoots: @Sendable () -> [DiscoveryWatchRoot]

        static let live = Scanners(
            sessions: { scope in
                switch scope {
                case .all: return SessionDiscovery.findDiscoveredSessions()
                case .sources(let sources): return SessionDiscovery.findDiscoveredSessions(sources: sources)
                }
            },
            codexDesktopSessions: {
                ConfigInstaller.isEnabled(source: "codex")
                    ? CodexDiscovery.findRecentCodexDesktopSessions()
                    : []
            },
            cursorSubagentIndex: {
                CursorSubagentTranscriptIndex.scan(home: FileManager.default.homeDirectoryForCurrentUser.path)
            },
            watchRoots: { SessionDiscovery.discoveryWatchRoots() }
        )

        static let inert = Scanners(
            sessions: { _ in [] },
            codexDesktopSessions: { [] },
            cursorSubagentIndex: { CursorSubagentTranscriptIndex(pathsBySessionId: [:], builtAt: Date()) },
            watchRoots: { [] }
        )

        /// `inert` in a test process, `live` otherwise.
        static var current: Scanners { RuntimeEnvironment.isRunningTests ? .inert : .live }
    }

    var scanners: Scanners
    /// Receives each scan's sessions, on the main actor.
    var onDiscovered: ([DiscoveredSession]) -> Void = { _ in }

    // Torn down from `deinit`, which may run off the main actor (AppState is
    // released there by async XCTest ARC). Only mutated on the main actor.
    nonisolated(unsafe) private var fsEventStream: FSEventStreamRef?
    nonisolated(unsafe) private var projectsWatcherBox: ProjectsWatcherBox?
    nonisolated(unsafe) private var scanTask: Task<Void, Never>?
    private var pendingRescan: DiscoveryScanScope?
    nonisolated(unsafe) private var codexDesktopScanTask: Task<Void, Never>?
    private var lastCodexDesktopPollAt: Date?
    /// Bumped by `stop()`: a scan from before it lands dropped, and leaves
    /// alone the handle of a scan started since.
    private var generation = 0
    /// From `stop()` until `start()`: a cleanup tick or watcher event still
    /// queued from before starts no scan.
    private var isStopped = false

    init(scanners: Scanners = .current) {
        self.scanners = scanners
    }

    deinit {
        // Must not use MainActor.assumeIsolated: this may run off the main
        // actor. Weak-boxed FSEvents + main-synced teardown keep it crash-free.
        tearDownProjectsWatcher()
        scanTask?.cancel()
        codexDesktopScanTask?.cancel()
    }

    /// Start discovering: the initial scan, then the watcher. Discovery runs
    /// from creation; this resumes it after `stop()`.
    func start() {
        isStopped = false
        startProjectsWatcher()
        requestScan()
    }

    /// Merge requests made during a scan into one follow-up scan.
    func requestScan(_ scope: DiscoveryScanScope = .all) {
        guard !isStopped else { return }
        if scanTask != nil {
            pendingRescan = pendingRescan?.merging(scope) ?? scope
            return
        }

        pendingRescan = nil
        let scan = scanners.sessions
        let generation = self.generation
        scanTask = Task.detached { [weak self] in
            let discovered = scan(scope)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return }
                guard !Task.isCancelled else {
                    self.scanTask = nil
                    return
                }
                self.onDiscovered(discovered)
                self.scanTask = nil
                if let pendingRescan = self.pendingRescan {
                    self.requestScan(pendingRescan)
                }
            }
        }
    }

    /// FSEvents is not guaranteed to report every append below
    /// `~/.codex/sessions` on all macOS/filesystem combinations. Reuse the
    /// cleanup tick as a low-frequency fallback, but only while Codex Desktop
    /// is running and only after the polling interval has elapsed.
    nonisolated static func shouldPollCodexDesktopDiscovery(
        runningBundleIdentifiers: Set<String>,
        lastPollAt: Date?,
        now: Date,
        interval: TimeInterval = 6
    ) -> Bool {
        guard runningBundleIdentifiers.contains(AppState.codexAppBundleId) else { return false }
        guard let lastPollAt else { return true }
        return now.timeIntervalSince(lastPollAt) >= interval
    }

    /// The cleanup tick's Codex Desktop poll (`shouldPollCodexDesktopDiscovery`).
    /// `runningBundleIdentifiers` is only asked for once the interval has
    /// elapsed: building it goes out to LaunchServices.
    func pollCodexDesktopIfDue(now: Date, runningBundleIdentifiers: () -> Set<String>) {
        guard !isStopped else { return }
        // Check the cheap clock predicate before the expensive app list: the poll
        // is rate-limited to every 6s, so five of every six ticks can skip it.
        let codexPollIntervalElapsed = lastCodexDesktopPollAt.map {
            now.timeIntervalSince($0) >= 6
        } ?? true
        if codexPollIntervalElapsed, Self.shouldPollCodexDesktopDiscovery(
            runningBundleIdentifiers: runningBundleIdentifiers(),
            lastPollAt: lastCodexDesktopPollAt,
            now: now
        ) {
            lastCodexDesktopPollAt = now
            requestCodexDesktopScan()
        }
    }

    /// Read Codex Desktop's threads from its state database; a request made
    /// while one read runs is dropped.
    func requestCodexDesktopScan() {
        guard !isStopped, codexDesktopScanTask == nil else { return }
        let scan = scanners.codexDesktopSessions
        let generation = self.generation
        codexDesktopScanTask = Task.detached { [weak self] in
            let discovered = scan()
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return }
                guard !Task.isCancelled else {
                    self.codexDesktopScanTask = nil
                    return
                }
                self.onDiscovered(discovered)
                self.codexDesktopScanTask = nil
            }
        }
    }

    /// FSEventStream on known session-store roots — fires when transcript/event files change.
    func startProjectsWatcher() {
        guard !isStopped, fsEventStream == nil else { return }
        let watchRoots = scanners.watchRoots()
        guard !watchRoots.isEmpty else { return }

        let paths = Set(watchRoots.map(\.path)).sorted()
        let box = ProjectsWatcherBox(roots: watchRoots)
        box.coordinator = self

        var context = FSEventStreamContext()
        // Unretained box is owned by `projectsWatcherBox` until
        // `tearDownProjectsWatcher()`; the weak back-pointer keeps callbacks
        // safe across an off-main deinit.
        context.info = Unmanaged.passUnretained(box).toOpaque()

        let stream = FSEventStreamCreate(
            nil,
            { (_, info, count, rawPaths, flags, _) in
                guard let info else { return }
                let box = Unmanaged<ProjectsWatcherBox>.fromOpaque(info).takeUnretainedValue()
                let paths = unsafeBitCast(rawPaths, to: NSArray.self)
                box.handleChange(
                    paths: paths as? [String] ?? [],
                    flags: Array(UnsafeBufferPointer(start: flags, count: count))
                )
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            2.0,  // 2-second latency (coalesces rapid writes)
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagNoDefer
                    | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagWatchRoot
            )
        )

        guard let stream = stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.projectsWatcherBox = box
        self.fsEventStream = stream
        log.info("Discovery watcher started on \(paths.joined(separator: ", "))")
    }

    /// Re-arm the watcher after the watched roots changed, and rescan at once
    /// so sessions already running under a newly added root show up.
    func restartProjectsWatcher() {
        guard !isStopped else { return }
        tearDownProjectsWatcher()
        startProjectsWatcher()
        requestScan()
    }

    /// Stop watching and scanning until `start()`: the watcher, both scans in
    /// flight (what they find is dropped), a pending rescan and the Codex
    /// Desktop poll's clock.
    func stop() {
        isStopped = true
        generation += 1
        tearDownProjectsWatcher()
        scanTask?.cancel()
        scanTask = nil
        pendingRescan = nil
        codexDesktopScanTask?.cancel()
        codexDesktopScanTask = nil
        lastCodexDesktopPollAt = nil
    }

    /// Called by FSEventStream when a known session-store directory changes.
    nonisolated fileprivate func handleProjectsDirChange(_ scope: DiscoveryScanScope) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            // FSEvents already coalesces writes with a two-second latency, and
            // requestScan() coalesces events that arrive during a scan.
            // Dropping events in an additional time window can miss the final
            // lifecycle write and leave the island showing stale state.
            self.requestScan(scope)
        }
    }

    /// Stops the FSEvents watcher on the main queue so Stop/Invalidate cannot
    /// race a queued callback. Safe to call from `deinit` (any thread).
    nonisolated private func tearDownProjectsWatcher() {
        let run = { [self] in tearDownProjectsWatcherAssumingMain() }
        if Thread.isMainThread {
            run()
        } else {
            DispatchQueue.main.sync(execute: run)
        }
    }

    /// FSEvents teardown; caller must already be on the main queue.
    nonisolated private func tearDownProjectsWatcherAssumingMain() {
        // Flip cancel before stopping so any already-queued callback no-ops
        // instead of touching a dying coordinator / freed box.
        projectsWatcherBox?.cancel()
        if let stream = fsEventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            fsEventStream = nil
        }
        let box = projectsWatcherBox
        projectsWatcherBox = nil
        // Keep the box alive until after previously queued main-queue
        // callbacks drain (Invalidate does not flush them).
        if let box {
            DispatchQueue.main.async { _ = box }
        }
    }
}
