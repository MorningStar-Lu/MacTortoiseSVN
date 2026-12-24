import Cocoa
import CoreTypes
import FinderSync
import FinderSyncBridge
import OSLog
import os
import StatusService
import StatusServiceXPC

private struct FinderSelectionContext {
    var menuKind: FIMenuKind
    var selectedURLPaths: [String]
    var targetedPath: String?
    var candidatePaths: [String]
    var selectedPaths: [String]
    var rootPath: String?
}

private final class FinderStatusSnapshotCache: Sendable {
    // Finder needs a synchronous menu response. SQLite reads and indexing run off the main thread.
    private let indexes = OSAllocatedUnfairLock(initialState: [String: FinderStatusIndex]())
    @MainActor private var visible: [String: Set<URL>] = [:]
    @MainActor private var directories: [String: Set<URL>] = [:]
    @MainActor private var published: [String: Set<URL>] = [:]
    @MainActor private var loads: [String: Task<Void, Never>] = [:]
    private static let logger = Logger(subsystem: "com.morningstar.MacTortoiseSVN.FinderSync", category: "badges")

    func index(for root: String) -> FinderStatusIndex? {
        indexes.withLock { $0[root] }
    }

    @MainActor func request(_ url: URL, root: String) {
        visible[root, default: []].insert(url)
        if let index = index(for: root) {
            applyBadge(to: url, index: index)
        } else if loads[root] == nil {
            reload(root)
        }
    }

    @MainActor func beginObserving(_ directory: URL, root: String) {
        directories[root, default: []].insert(directory)
        reload(root)
    }

    @MainActor func endObserving(_ directory: URL, root: String) {
        directories[root]?.remove(directory)
        if directories[root]?.isEmpty == true {
            directories[root] = nil
        }
        visible[root] = visible[root]?.filter {
            $0.deletingLastPathComponent().standardizedFileURL.path != directory.standardizedFileURL.path
        }
        published[root] = published[root]?.filter { $0.deletingLastPathComponent().path != directory.path }
        if directories[root] == nil && visible[root]?.isEmpty != false {
            visible[root] = nil
            published[root] = nil
            loads.removeValue(forKey: root)?.cancel()
            indexes.withLock { $0[root] = nil }
        }
    }

    @MainActor func reloadVisible() {
        for root in Set(directories.keys).union(visible.keys) {
            reload(root)
        }
    }

    @MainActor private func reload(_ root: String) {
        loads[root]?.cancel()
        loads[root] = Task { [weak self] in
            let index = await Self.readIndex(root)
            guard !Task.isCancelled, let self else { return }
            loads[root] = nil
            guard let index else {
                Self.logger.info("No cached badge snapshot for the observed working copy")
                return
            }
            indexes.withLock { $0[root] = index }
            let openFolders = Set((directories[root] ?? []).map(\.path))
            let targets = index.badgeTargets(requested: visible[root] ?? [], openFolders: openFolders)
            for url in (published[root] ?? []).subtracting(targets) {
                FIFinderSyncController.default().setBadgeIdentifier("", for: url)
            }
            published[root] = targets
            Self.logger.info("Updating \(targets.count) badges in \(openFolders.count) open directories")
            for url in targets {
                applyBadge(to: url, index: index)
            }
        }
    }

    private static func readIndex(_ root: String) async -> FinderStatusIndex? {
        let databaseURL = StatusServiceConfiguration.defaultDatabaseURL(for: root)
        do {
            let store = try SQLiteStatusCacheStore(databaseURL: databaseURL, readOnly: true)
            guard let snapshot = try await store.loadSnapshot(for: root) else { return nil }
            return FinderStatusIndex(snapshot: snapshot)
        } catch {
            logger.error("Cannot read badge snapshot: \(error.localizedDescription)")
            return nil
        }
    }

    @MainActor private func applyBadge(to url: URL, index: FinderStatusIndex) {
        let identifier = index.badge(for: url.path)?.badgeIdentifier ?? ""
        FIFinderSyncController.default().setBadgeIdentifier(identifier, for: url)
    }
}

@objc(FinderSyncExtension)
public final class FinderSyncExtension: FIFinderSync {
    private let logger = Logger(
        subsystem: "com.morningstar.MacTortoiseSVN.FinderSync",
        category: "extension"
    )
    private let finderController = FIFinderSyncController.default()
    private let monitoredRootsStore = MacSVNMonitoredRootsStore()
    private let workbenchCommandStore = MacSVNWorkbenchCommandStore()
    private let statusSnapshotCache = FinderStatusSnapshotCache()
    private let menuBuilder = FinderContextMenuBuilder()
    private var cachedMonitoredRoots: [String] = []
    private var lastMenuSelectionContext: FinderSelectionContext?

    override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleMonitoredRootsDidChange(_:)),
            name: MacSVNMonitoredRootsStore.distributedNotificationName,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleSnapshotDidChange(_:)),
            name: StatusServiceHost.snapshotDidChange,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        registerKnownBadges()
        reloadMonitoredRoots()
        DistributedNotificationCenter.default().post(
            name: MacSVNMonitoredRootsStore.distributedRequestNotificationName,
            object: nil
        )
        diagnosticLog("init loaded cached monitored roots and requested refresh")
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    public override func beginObservingDirectory(at url: URL) {
        guard let root = rootPathForURL(url) else { return }
        diagnosticLog("beginObservingDirectory path=\(url.path)")
        Task { @MainActor [statusSnapshotCache] in
            statusSnapshotCache.beginObserving(url, root: root)
        }
    }

    public override func endObservingDirectory(at url: URL) {
        guard let root = rootPathForURL(url) else { return }
        Task { @MainActor [statusSnapshotCache] in
            statusSnapshotCache.endObserving(url, root: root)
        }
    }

    public override func requestBadgeIdentifier(for url: URL) {
        guard let root = rootPathForURL(url) else {
            finderController.setBadgeIdentifier("", for: url)
            return
        }
        Task { @MainActor [statusSnapshotCache] in
            statusSnapshotCache.request(url, root: root)
        }
    }

    @objc private func handleSnapshotDidChange(_ notification: Notification) {
        logger.info("Snapshot changed")
        Task { @MainActor [statusSnapshotCache] in
            statusSnapshotCache.reloadVisible()
        }
    }

    public override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let language = MacSVNLanguageStore().loadLanguage()
        let localizer = MacSVNLocalizer(language: language)
        let menu = NSMenu(title: localizer.finderMenuTitle)
        menu.autoenablesItems = false
        let context = resolvedSelectionContext(menuKind: menuKind)
        lastMenuSelectionContext = context
        diagnosticLog(
            "menu kind=\(menuKindDescription(menuKind)) raw=\(menuKind.rawValue) " +
            "selectedURLs=\(summarizePaths(context.selectedURLPaths)) " +
            "targeted=\(context.targetedPath ?? "nil") " +
            "candidates=\(summarizePaths(context.candidatePaths)) " +
            "selected=\(summarizePaths(context.selectedPaths)) " +
            "root=\(context.rootPath ?? "nil")"
        )

        guard let rootPath = context.rootPath else {
            let fallbackItem = NSMenuItem(
                title: localizer.title(for: .openInWorkbench),
                action: #selector(handleOpenInWorkbenchMenuItem(_:)),
                keyEquivalent: ""
            )
            fallbackItem.target = self
            menu.addItem(fallbackItem)
            return menu
        }

        let resolvedActions = menuBuilder.actions(
            for: context.selectedPaths,
            index: statusSnapshotCache.index(for: rootPath),
            language: language
        )
        diagnosticLog(
            "menu actions count=\(resolvedActions.count) states=" +
            resolvedActions
                .map { "\($0.command.rawValue)=\($0.isEnabled)" }
                .joined(separator: "|")
        )

        for action in resolvedActions {
            let item = NSMenuItem(
                title: action.title,
                action: selector(for: action.command),
                keyEquivalent: ""
            )
            item.target = self
            item.isEnabled = action.isEnabled
            menu.addItem(item)
        }
        return menu
    }

    @objc
    private func handleUpdateWorkingCopyMenuItem(_ sender: NSMenuItem) {
        handleMenuCommand(.updateWorkingCopy, sender: sender)
    }

    @objc
    private func handleAddSelectedMenuItem(_ sender: NSMenuItem) {
        handleMenuCommand(.addSelected, sender: sender)
    }

    @objc
    private func handleCommitSelectedMenuItem(_ sender: NSMenuItem) {
        handleMenuCommand(.commitSelected, sender: sender)
    }

    @objc
    private func handleDiffSelectedMenuItem(_ sender: NSMenuItem) {
        handleMenuCommand(.diffSelected, sender: sender)
    }

    @objc
    private func handleRefreshNowMenuItem(_ sender: NSMenuItem) {
        handleMenuCommand(.refreshNow, sender: sender)
    }

    @objc
    private func handleOpenInWorkbenchMenuItem(_ sender: NSMenuItem) {
        handleMenuCommand(.openInWorkbench, sender: sender)
    }

    private func handleMenuCommand(_ command: FinderMenuCommand, sender: NSMenuItem) {
        diagnosticLog(
            "handleMenuItem invoked command=\(command.rawValue) title=\(sender.title)"
        )
        let context = lastMenuSelectionContext ?? resolvedSelectionContext(menuKind: .contextualMenuForItems)
        let selectedPaths = context.selectedPaths
        let rootPath = context.rootPath
        diagnosticLog(
            "handleMenuItem command=\(command.rawValue) selected=\(selectedPaths.count) root=\(rootPath ?? "nil")"
        )

        openHostApp(command: command, rootPath: rootPath, selectedPaths: selectedPaths)
    }

    private func registerKnownBadges() {
        for badge in FinderBadgeKind.allCases {
            finderController.setBadgeImage(
                finderStatusBadgeImage(for: badge),
                label: badge.badgeLabel,
                forBadgeIdentifier: badge.badgeIdentifier
            )
        }
    }

    private func finderStatusBadgeImage(for badge: FinderBadgeKind) -> NSImage {
        let size = NSSize(width: 64, height: 64)
        let image = NSImage(size: size)
        image.lockFocus()

        NSGraphicsContext.current?.imageInterpolation = .high
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: size).fill()

        let badgeRect = NSRect(x: 6, y: 6, width: 52, height: 52)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 7
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)

        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        let basePath = NSBezierPath(ovalIn: badgeRect)
        badge.fillColor.setFill()
        basePath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.94).setStroke()
        basePath.lineWidth = 5
        basePath.stroke()

        drawSymbol(for: badge, in: badgeRect.insetBy(dx: 12, dy: 12))

        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    private func drawSymbol(for badge: FinderBadgeKind, in rect: NSRect) {
        let symbol = badge.symbol as NSString
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: CGFloat(badge.symbolFontSize), weight: .black),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ]
        let symbolSize = symbol.size(withAttributes: attributes)
        let textRect = NSRect(
            x: rect.midX - symbolSize.width / 2,
            y: rect.midY - symbolSize.height / 2 - CGFloat(badge.symbolBaselineOffset),
            width: symbolSize.width,
            height: symbolSize.height
        )
        symbol.draw(in: textRect, withAttributes: attributes)
    }

    @objc
    private func handleMonitoredRootsDidChange(_ notification: Notification) {
        diagnosticLog("handleMonitoredRootsDidChange")
        reloadMonitoredRoots()
    }

    private func reloadMonitoredRoots() {
        applyMonitoredRoots(monitoredRootsStore.loadRoots())
    }

    private func applyMonitoredRoots(_ monitoredRoots: [String]) {
        let normalizedRoots = Array(
            Set(monitoredRoots.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        ).sorted()
        if normalizedRoots == cachedMonitoredRoots && !normalizedRoots.isEmpty { return }
        let directoryURLs = normalizedRoots.map { URL(fileURLWithPath: $0, isDirectory: true) }
        cachedMonitoredRoots = normalizedRoots

        if normalizedRoots.isEmpty {
            diagnosticLog("applyMonitoredRoots empty")
        } else {
            diagnosticLog("applyMonitoredRoots count=\(normalizedRoots.count)")
        }

        diagnosticLog(
            "reloadMonitoredRoots roots=\(normalizedRoots.joined(separator: ",")) " +
            "effective=\(directoryURLs.map { $0.path }.joined(separator: ","))"
        )
        finderController.directoryURLs = Set(directoryURLs)
    }

    private func resolvedSelectionContext(menuKind: FIMenuKind) -> FinderSelectionContext {
        let selectedURLs = (finderController.selectedItemURLs() ?? [])
            .map(\.standardizedFileURL)
        let targetedURL = finderController.targetedURL()?.standardizedFileURL

        let candidateURLs: [URL]
        if menuKind == .contextualMenuForContainer, let targetedURL {
            candidateURLs = [targetedURL]
        } else if !selectedURLs.isEmpty {
            candidateURLs = selectedURLs
        } else if let targetedURL {
            candidateURLs = [targetedURL]
        } else {
            candidateURLs = []
        }

        let selectedPaths = candidateURLs.map(\.path)
        let rootPath = candidateURLs.first.flatMap(rootPathForURL(_:))

        return FinderSelectionContext(
            menuKind: menuKind,
            selectedURLPaths: selectedURLs.map(\.path),
            targetedPath: targetedURL?.path,
            candidatePaths: candidateURLs.map(\.path),
            selectedPaths: selectedPaths,
            rootPath: rootPath
        )
    }

    private func rootPathForURL(_ url: URL) -> String? {
        let standardizedPath = url.standardizedFileURL.path
        return cachedMonitoredRoots
            .filter { standardizedPath == $0 || standardizedPath.hasPrefix($0 + "/") }
            .max(by: { $0.count < $1.count })
    }

    private func openHostApp(
        command: FinderMenuCommand,
        rootPath: String?,
        selectedPaths: [String]
    ) {
        guard let hostAppURL = hostAppURL() else {
            return
        }

        workbenchCommandStore.saveCommand(
            MacSVNWorkbenchCommand(
                command: command,
                rootPath: rootPath,
                selectedPaths: selectedPaths
            )
        )

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let bundleIdentifier = MacSVNXPCConstants.workbenchBundleIdentifier

        if let runningApp = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        ).first {
            diagnosticLog("openHostApp activatingRunningApp bundleIdentifier=\(bundleIdentifier)")
            runningApp.activate(options: [.activateAllWindows])
            return
        }

        let logger = self.logger
        NSWorkspace.shared.openApplication(at: hostAppURL, configuration: configuration) {
            runningApp, error in
            if let error {
                Self.diagnosticLog(
                    "openHostApp failed error=\(error.localizedDescription)",
                    logger: logger
                )
                return
            }

            Self.diagnosticLog(
                "openHostApp completed pid=\(runningApp?.processIdentifier ?? 0) " +
                "bundleIdentifier=\(runningApp?.bundleIdentifier ?? "nil")",
                logger: logger
            )
        }
    }

    private func hostAppURL() -> URL? {
        Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func diagnosticLog(_ message: String) {
        Self.diagnosticLog(message, logger: logger)
    }

    private static func diagnosticLog(_ message: String, logger: Logger) {
        logger.info("\(message, privacy: .public)")
        writeDiagnosticLog(message)
    }

    private static func writeDiagnosticLog(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(timestamp)] \(message)\n"
        guard let logURL = macSVNDiagnosticLogURL(fileName: "finder-sync-debug.log") else {
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard let data = line.data(using: .utf8) else {
                return
            }
            if FileManager.default.fileExists(atPath: logURL.path),
               let handle = try? FileHandle(forWritingTo: logURL) {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try data.write(to: logURL, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: logURL.path
                )
            }
        } catch {
            return
        }
    }

    private func menuKindDescription(_ menuKind: FIMenuKind) -> String {
        switch menuKind {
        case .contextualMenuForItems:
            return "items"
        case .contextualMenuForContainer:
            return "container"
        case .contextualMenuForSidebar:
            return "sidebar"
        case .toolbarItemMenu:
            return "toolbar"
        @unknown default:
            return "unknown"
        }
    }

    private func summarizePaths(_ paths: [String], limit: Int = 4) -> String {
        guard !paths.isEmpty else {
            return "[]"
        }

        let normalizedPaths = paths.map { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
        let displayed = normalizedPaths.prefix(limit).joined(separator: " | ")
        if normalizedPaths.count > limit {
            return "[\(displayed) | +\(normalizedPaths.count - limit) more]"
        }
        return "[\(displayed)]"
    }

    private func selector(for command: FinderMenuCommand) -> Selector {
        switch command {
        case .updateWorkingCopy:
            return #selector(handleUpdateWorkingCopyMenuItem(_:))
        case .addSelected:
            return #selector(handleAddSelectedMenuItem(_:))
        case .commitSelected:
            return #selector(handleCommitSelectedMenuItem(_:))
        case .diffSelected:
            return #selector(handleDiffSelectedMenuItem(_:))
        case .refreshNow:
            return #selector(handleRefreshNowMenuItem(_:))
        case .openInWorkbench:
            return #selector(handleOpenInWorkbenchMenuItem(_:))
        }
    }
}

private extension FinderBadgeKind {
    var fillColor: NSColor {
        switch self {
        case .normal:
            return NSColor(calibratedRed: 0.12, green: 0.65, blue: 0.31, alpha: 1)
        case .modified, .descendantDirty:
            return NSColor(calibratedRed: 246 / 255, green: 166 / 255, blue: 35 / 255, alpha: 1)
        case .added:
            return NSColor(calibratedRed: 52 / 255, green: 199 / 255, blue: 89 / 255, alpha: 1)
        case .deleted:
            return NSColor(calibratedRed: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 1)
        case .conflicted:
            return NSColor(calibratedRed: 191 / 255, green: 90 / 255, blue: 242 / 255, alpha: 1)
        case .unversioned:
            return NSColor(calibratedRed: 0 / 255, green: 122 / 255, blue: 255 / 255, alpha: 1)
        }
    }
}
