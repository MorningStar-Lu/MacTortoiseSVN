import CoreTypes
import Foundation

public enum MacSVNLanguage: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String {
        rawValue
    }

    public var nativeDisplayName: String {
        switch self {
        case .english:
            return "English"
        case .simplifiedChinese:
            return "中文"
        }
    }

    public static func automaticDefault(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> MacSVNLanguage {
        guard let identifier = preferredLanguages.first?.lowercased() else {
            return .english
        }
        return identifier.hasPrefix("zh") ? .simplifiedChinese : .english
    }
}

public struct MacSVNLanguageStore: Sendable {
    public static let appGroupSuiteName = MacSVNStorage.groupIdentifier

    static var groupDefaults: UserDefaults? {
        guard MacSVNStorage.groupContainer != nil else { return nil }
        return UserDefaults(suiteName: appGroupSuiteName)
    }
    public static let userDefaultsKey = "MacSVNPreferredLanguage"

    public init() {
    }

    public func loadLanguage() -> MacSVNLanguage {
        let sharedDefaults = Self.groupDefaults
        let rawValue = sharedDefaults?.string(forKey: Self.userDefaultsKey)
            ?? UserDefaults.standard.string(forKey: Self.userDefaultsKey)

        if let rawValue, let language = MacSVNLanguage(rawValue: rawValue) {
            return language
        }

        if
            let storageURL,
            let data = try? Data(contentsOf: storageURL),
            let storedRawValue = try? JSONDecoder().decode(String.self, from: data),
            let language = MacSVNLanguage(rawValue: storedRawValue)
        {
            return language
        }

        return MacSVNLanguage.automaticDefault()
    }

    public func saveLanguage(_ language: MacSVNLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: Self.userDefaultsKey)

        if let sharedDefaults = Self.groupDefaults {
            sharedDefaults.set(language.rawValue, forKey: Self.userDefaultsKey)
        }

        do {
            guard let directoryURL = macSVNSharedAppSupportDirectory() else {
                return
            }
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
            let data = try JSONEncoder().encode(language.rawValue)
            guard let storageURL else {
                return
            }
            try data.write(to: storageURL, options: .atomic)
        } catch {
            return
        }
    }

    private var storageURL: URL? {
        macSVNSharedAppSupportDirectory()?.appending(path: "language.json")
    }
}

public struct MacSVNMonitoredRootsStore: Sendable {
    public static let distributedNotificationName = Notification.Name(
        "com.morningstar.MacTortoiseSVN.monitoredRootsDidChange"
    )
    public static let distributedRequestNotificationName = Notification.Name(
        "com.morningstar.MacTortoiseSVN.monitoredRootsRequest"
    )
    public static let distributedNotificationRootsKey = "roots"
    public static let userDefaultsKey = "MacSVNMonitoredRoots"

    public init() {
    }

    public func loadRoots() -> [String] {
        for storageURL in storageURLs {
            if let data = try? Data(contentsOf: storageURL),
               let paths = try? JSONDecoder().decode([String].self, from: data) {
                return Array(Set(paths.map(standardizedPath))).sorted()
            }
        }
        let paths = MacSVNLanguageStore.groupDefaults?.stringArray(forKey: Self.userDefaultsKey) ?? []
        return Array(Set(paths.map(standardizedPath))).sorted()
    }

    public func saveRoots(_ roots: [String]) {
        let normalizedRoots = Array(Set(roots.map(standardizedPath))).sorted()
        let sharedDefaults = MacSVNLanguageStore.groupDefaults
        sharedDefaults?.set(normalizedRoots, forKey: Self.userDefaultsKey)
        let data = try? JSONEncoder().encode(normalizedRoots)

        if let data {
            if let storageURL = storageURLs.first {
                do {
                    try FileManager.default.createDirectory(
                        at: storageURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                    try data.write(to: storageURL, options: .atomic)
                } catch {
                    return
                }
            }
        }

        DistributedNotificationCenter.default().post(
            name: Self.distributedNotificationName,
            object: nil,
            userInfo: [Self.distributedNotificationRootsKey: normalizedRoots]
        )
    }

    public func rootPath(containing path: String) -> String? {
        let standardized = standardizedPath(path)
        return loadRoots()
            .filter { standardized == $0 || standardized.hasPrefix($0 + "/") }
            .max(by: { $0.count < $1.count })
    }

    private var storageURLs: [URL] {
        var directories = [MacSVNStorage.finderDirectory]
        if !isRunningInsideExtension() {
            let support = userApplicationSupportDirectory()
            directories.append(support.appending(path: "MacTortoiseSVN"))
            directories.append(support.appending(path: "MacSVNWorkbench"))
        }
        if let group = MacSVNStorage.groupContainer {
            directories.append(group.appending(path: "MacSVNWorkbench"))
        }
        return directories.map { $0.appending(path: "monitored-roots.json") }
    }
}

public struct MacSVNWorkbenchCommand: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var issuedAt: Date
    public var command: FinderMenuCommand
    public var rootPath: String?
    public var selectedPaths: [String]

    public init(
        id: UUID = UUID(),
        issuedAt: Date = Date(),
        command: FinderMenuCommand,
        rootPath: String?,
        selectedPaths: [String]
    ) {
        self.id = id
        self.issuedAt = issuedAt
        self.command = command
        self.rootPath = rootPath.map(standardizedPath)
        self.selectedPaths = Array(Set(selectedPaths.map(standardizedPath))).sorted()
    }
}

public struct MacSVNWorkbenchCommandStore: Sendable {
    public static let distributedNotificationName = Notification.Name(
        "com.morningstar.MacTortoiseSVN.workbenchCommandDidChange"
    )
    public static let userDefaultsKey = "MacSVNWorkbenchCommand"

    public init() {
    }

    public func loadCommand() -> MacSVNWorkbenchCommand? {
        guard let data = try? Data(contentsOf: storageURL) else { return nil }
        return try? JSONDecoder().decode(MacSVNWorkbenchCommand.self, from: data)
    }

    public func saveCommand(_ command: MacSVNWorkbenchCommand) {
        let fileManager = FileManager.default
        let directoryURL = storageURL.deletingLastPathComponent()

        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
            let data = try JSONEncoder().encode(command)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            Self.distributedNotificationName, object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    public func clearCommand(id: UUID? = nil) {
        if let id, loadCommand()?.id != id { return }
        try? FileManager.default.removeItem(at: storageURL)
    }

    private var storageURL: URL {
        MacSVNStorage.finderDirectory.appending(path: "workbench-command.json")
    }
}

public struct MacSVNLocalizer: Sendable {
    public let language: MacSVNLanguage

    public init(language: MacSVNLanguage) {
        self.language = language
    }

    public var appTitle: String { choose(english: "MacTortoiseSVN", chinese: "MacTortoiseSVN") }
    public var appSubtitle: String {
        choose(
            english: "Phase 1-4 prototype: Rust status core, Swift status service, add/commit bridge, and a minimal macOS desktop shell.",
            chinese: "第 1 到 4 阶段原型：Rust 状态核心、Swift 状态服务、Add/Commit 桥接，以及一个最小可用的 macOS 桌面壳。"
        )
    }
    public var watcherOn: String { choose(english: "Watcher On", chinese: "监听已开启") }
    public var watcherOff: String { choose(english: "Watcher Off", chinese: "监听已关闭") }
    public var rustBridge: String { choose(english: "Rust Bridge", chinese: "Rust 桥接") }
    public var sqliteCache: String { choose(english: "SQLite Cache", chinese: "SQLite 缓存") }
    public var languageTitle: String { choose(english: "Language", chinese: "语言") }
    public var workingCopy: String { choose(english: "Working Copy", chinese: "工作副本") }
    public var chooseWorkingCopyPlaceholder: String {
        choose(english: "Choose an SVN working copy path", chinese: "选择一个 SVN 工作副本路径")
    }
    public var chooseFolder: String { choose(english: "Choose Folder", chinese: "选择文件夹") }
    public var chooseWorkingCopyPanelMessage: String {
        choose(english: "Choose an SVN working copy folder", chinese: "选择一个 SVN 工作副本文件夹")
    }
    public var selected: String { choose(english: "Selected", chinese: "已选") }
    public var dirty: String { choose(english: "Dirty", chinese: "变更") }
    public var unversioned: String { choose(english: "Unversioned", chinese: "未纳管") }
    public var badgeCache: String { choose(english: "Badge Cache", chinese: "徽标缓存") }
    public var actions: String { choose(english: "Actions", chinese: "操作") }
    public var refreshSnapshot: String { choose(english: "Refresh Snapshot", chinese: "刷新快照") }
    public var refreshIfNeeded: String { choose(english: "Refresh If Needed", chinese: "按需刷新") }
    public var startWatcher: String { choose(english: "Start Watcher", chinese: "启动监听") }
    public var stopWatcher: String { choose(english: "Stop Watcher", chinese: "停止监听") }
    public var selectActionable: String { choose(english: "Select Actionable", chinese: "选择可操作项") }
    public var clearSelection: String { choose(english: "Clear Selection", chinese: "清空选择") }
    public var commitMessagePlaceholder: String {
        choose(english: "Commit message", chinese: "提交说明")
    }
    public var addSelected: String { choose(english: "Add Selected", chinese: "添加所选") }
    public var commitSelected: String { choose(english: "Commit Selected", chinese: "提交所选") }
    public var status: String { choose(english: "Status", chinese: "状态") }
    public var workingCopyEntries: String { choose(english: "Working Copy Entries", chinese: "工作副本条目") }
    public var folder: String { choose(english: "Folder", chinese: "文件夹") }
    public var props: String { choose(english: "Props", chinese: "属性") }
    public var loadingDiffProfiles: String {
        choose(english: "Loading diff profiles...", chinese: "正在加载对比工具配置...")
    }
    public var noEntriesLoadedTitle: String {
        choose(english: "No entries loaded yet.", chinese: "还没有加载任何条目。")
    }
    public var noEntriesLoadedDescription: String {
        choose(
            english: "Run a refresh to populate this list from the Rust SVN bridge. Unversioned files can be added here, and modified paths can be committed once selected.",
            chinese: "执行一次刷新后，这里会从 Rust SVN 桥接加载条目。未纳管文件可以在这里添加，已修改路径在选中后可以直接提交。"
        )
    }
    public var noWorkingCopySelected: String {
        choose(english: "No working copy selected.", chinese: "还没有选择工作副本。")
    }
    public var chooseWorkingCopyPrompt: String {
        choose(english: "Choose a working copy to load SVN status.", chinese: "请选择一个工作副本来加载 SVN 状态。")
    }
    public var refreshFailed: String { choose(english: "Refresh failed.", chinese: "刷新失败。") }
    public var watcherStarted: String { choose(english: "Background watcher started.", chinese: "后台监听已启动。") }
    public var watcherStopped: String { choose(english: "Background watcher stopped.", chinese: "后台监听已停止。") }
    public var watcherUpdateFailed: String { choose(english: "Watcher update failed.", chinese: "监听状态更新失败。") }
    public var addFailed: String { choose(english: "Add failed.", chinese: "添加失败。") }
    public var commitFailed: String { choose(english: "Commit failed.", chinese: "提交失败。") }
    public func finderCommandLoadingText(_ commandTitle: String, pathCount: Int) -> String {
        choose(
            english: "Received Finder command: \(commandTitle). Loading \(pathCount) selected path(s)...",
            chinese: "已收到访达命令：\(commandTitle)。正在加载 \(pathCount) 个所选路径..."
        )
    }
    public func finderCommandReadyText(_ commandTitle: String, selectedCount: Int) -> String {
        choose(
            english: "Finder command ready: \(commandTitle). Loaded \(selectedCount) selected path(s).",
            chinese: "访达命令已就绪：\(commandTitle)。已载入 \(selectedCount) 个所选路径。"
        )
    }
    public func finderCommitReadyText(selectedCount: Int) -> String {
        choose(
            english: "Loaded \(selectedCount) selected path(s) from Finder. Enter a commit message to continue.",
            chinese: "已从访达载入 \(selectedCount) 个所选路径，请填写提交说明后继续。"
        )
    }
    public func finderDiffReadyText(selectedCount: Int) -> String {
        guard selectedCount > 0 else {
            return choose(
                english: "No changes found for the Finder selection.",
                chinese: "访达所选路径没有可比较的变更。"
            )
        }
        return choose(
            english: "Loaded \(selectedCount) path(s) from Finder for comparison.",
            chinese: "已从访达载入 \(selectedCount) 个路径进行比较。"
        )
    }
    public var invalidWorkingCopyRoot: String {
        choose(english: "The selected working copy path is invalid.", chinese: "所选工作副本路径无效。")
    }
    public func workingCopyPathNotFoundText(_ path: String) -> String {
        choose(
            english: "The selected working copy path does not exist: \(path)",
            chinese: "所选工作副本路径不存在：\(path)"
        )
    }
    public func workingCopyPathIsNotDirectoryText(_ path: String) -> String {
        choose(
            english: "The selected working copy path is not a folder: \(path)",
            chinese: "所选工作副本路径不是文件夹：\(path)"
        )
    }
    public var notConfigured: String {
        choose(
            english: "The workbench could not initialize the status service or SVN bridge.",
            chinese: "工作台未能初始化状态服务或 SVN 桥接。"
        )
    }
    public var selectWorkingCopyFirstError: String {
        choose(english: "Please choose a working copy first.", chinese: "请先选择一个工作副本。")
    }
    public var chooseBeforeWatcherError: String {
        choose(
            english: "Please choose a working copy before starting the background watcher.",
            chinese: "请先选择一个工作副本，再启动后台监听。"
        )
    }
    public var selectUnversionedToAddError: String {
        choose(
            english: "Select one or more unversioned files or folders to add.",
            chinese: "请选择一个或多个未纳管的文件或文件夹来添加。"
        )
    }
    public var emptyCommitMessageError: String {
        choose(english: "Commit message cannot be empty.", chinese: "提交说明不能为空。")
    }
    public var selectModifiedToCommitError: String {
        choose(
            english: "Select one or more modified paths to commit.",
            chinese: "请选择一个或多个已修改路径来提交。"
        )
    }
    public var finderMenuTitle: String { "MacTortoiseSVN" }

    public func lastRefreshText(_ dateText: String) -> String {
        choose(english: "Last refresh: \(dateText)", chinese: "上次刷新：\(dateText)")
    }

    public func loadedEntriesText(entryCount: Int, badgeCount: Int) -> String {
        choose(
            english: "Loaded \(entryCount) paths, with \(badgeCount) badge entries cached.",
            chinese: "已加载 \(entryCount) 个路径，缓存中有 \(badgeCount) 个徽标条目。"
        )
    }

    public func loadedCountText(_ count: Int) -> String {
        choose(english: "\(count) loaded", chinese: "已加载 \(count) 项")
    }

    public func addSucceededText(pathCount: Int) -> String {
        choose(english: "Added \(pathCount) path(s) to SVN.", chinese: "已将 \(pathCount) 个路径添加到 SVN。")
    }

    public func commitSucceededText(pathCount: Int, revision: Int64) -> String {
        choose(
            english: "Committed \(pathCount) path(s) as r\(revision).",
            chinese: "已提交 \(pathCount) 个路径，版本号为 r\(revision)。"
        )
    }

    public func title(for status: VersionControlStatus) -> String {
        switch status {
        case .normal:
            return choose(english: "Normal", chinese: "正常")
        case .modified:
            return choose(english: "Modified", chinese: "已修改")
        case .added:
            return choose(english: "Added", chinese: "已添加")
        case .deleted:
            return choose(english: "Deleted", chinese: "已删除")
        case .conflicted:
            return choose(english: "Conflicted", chinese: "有冲突")
        case .ignored:
            return choose(english: "Ignored", chinese: "已忽略")
        case .external:
            return choose(english: "External", chinese: "外部")
        case .locked:
            return choose(english: "Locked", chinese: "已锁定")
        case .missing:
            return choose(english: "Missing", chinese: "已丢失")
        case .replaced:
            return choose(english: "Replaced", chinese: "已替换")
        case .incomplete:
            return choose(english: "Incomplete", chinese: "不完整")
        case .obstructed:
            return choose(english: "Obstructed", chinese: "被阻塞")
        case .unversioned:
            return choose(english: "Unversioned", chinese: "未纳管")
        }
    }

    public func title(for command: FinderMenuCommand) -> String {
        switch command {
        case .updateWorkingCopy:
            return choose(english: "Update Working Copy", chinese: "拉取")
        case .addSelected:
            return choose(english: "Add to SVN...", chinese: "添加到 SVN...")
        case .commitSelected:
            return choose(english: "Commit Selected...", chinese: "提交所选...")
        case .diffSelected:
            return choose(english: "Diff Selected", chinese: "比较所选")
        case .refreshNow:
            return choose(english: "Refresh Cached Status", chinese: "刷新缓存状态")
        case .openInWorkbench:
            return choose(english: "Open in MacTortoiseSVN", chinese: "在 MacTortoiseSVN 中打开")
        }
    }

    private func choose(english: String, chinese: String) -> String {
        switch language {
        case .english:
            return english
        case .simplifiedChinese:
            return chinese
        }
    }
}

public enum FinderBadgeKind: String, Sendable, Hashable, Codable, CaseIterable {
    case normal
    case modified
    case added
    case deleted
    case conflicted
    case unversioned
    case descendantDirty

    public var badgeIdentifier: String {
        rawValue
    }

    public var badgeLabel: String {
        switch self {
        case .normal:
            return "Up to date"
        case .modified:
            return "Modified"
        case .added:
            return "Added"
        case .deleted:
            return "Deleted"
        case .conflicted:
            return "Conflicted"
        case .unversioned:
            return "Unversioned"
        case .descendantDirty:
            return "Contains changes"
        }
    }

    public var symbol: String {
        switch self {
        case .normal:
            return "✓"
        case .modified:
            return "M"
        case .added:
            return "+"
        case .deleted:
            return "-"
        case .conflicted:
            return "!"
        case .unversioned:
            return "?"
        case .descendantDirty:
            return "..."
        }
    }

    public var symbolFontSize: Double {
        switch self {
        case .descendantDirty:
            return 18
        case .normal, .modified, .added, .deleted, .conflicted, .unversioned:
            return 28
        }
    }

    public var symbolBaselineOffset: Double {
        switch self {
        case .added:
            return 1
        case .deleted:
            return -1
        case .descendantDirty:
            return 2
        case .normal, .modified, .conflicted, .unversioned:
            return 0
        }
    }
}

public struct FinderBadgeAssignment: Sendable, Hashable, Codable, Identifiable {
    public var path: String
    public var kind: FinderBadgeKind

    public var id: String {
        path
    }

    public var badgeIdentifier: String {
        kind.badgeIdentifier
    }

    public var badgeLabel: String {
        kind.badgeLabel
    }

    public init(path: String, kind: FinderBadgeKind) {
        self.path = path
        self.kind = kind
    }
}

public struct FinderBadgeRequest: Sendable, Hashable, Codable {
    public var rootPath: String
    public var visiblePaths: [String]

    public init(rootPath: String, visiblePaths: [String]) {
        self.rootPath = rootPath
        self.visiblePaths = visiblePaths
    }
}

public struct FinderBadgeResponse: Sendable, Hashable, Codable {
    public var assignments: [FinderBadgeAssignment]

    public init(assignments: [FinderBadgeAssignment]) {
        self.assignments = assignments
    }
}

public enum FinderMenuCommand: String, Sendable, Hashable, Codable, CaseIterable {
    case updateWorkingCopy
    case addSelected
    case commitSelected
    case diffSelected
    case refreshNow
    case openInWorkbench
}

public struct FinderMenuActionDescriptor: Sendable, Hashable, Codable, Identifiable {
    public var command: FinderMenuCommand
    public var title: String
    public var isEnabled: Bool

    public var id: String {
        command.rawValue
    }

    public init(command: FinderMenuCommand, title: String, isEnabled: Bool = true) {
        self.command = command
        self.title = title
        self.isEnabled = isEnabled
    }
}

public struct FinderMenuRequest: Sendable, Hashable, Codable {
    public var rootPath: String
    public var selectedPaths: [String]

    public init(rootPath: String, selectedPaths: [String]) {
        self.rootPath = rootPath
        self.selectedPaths = selectedPaths
    }
}

public struct FinderMenuResponse: Sendable, Hashable, Codable {
    public var actions: [FinderMenuActionDescriptor]

    public init(actions: [FinderMenuActionDescriptor]) {
        self.actions = actions
    }
}

/// Built once per snapshot, shared by badge requests and synchronous Finder menus.
public struct FinderStatusIndex: Sendable {
    private var badges: [String: FinderBadgeKind] = [:]

    public init(snapshot: BadgeSnapshot) {
        let root = standardizedPath(snapshot.rootPath)
        let prefix = root == "/" ? "/" : root + "/"
        for (path, status) in snapshot.entries {
            let path = standardizedPath(path)
            guard path == root || path.hasPrefix(prefix), let badge = badgeKind(for: status) else {
                continue
            }
            if badge != .normal || badges[path] == nil {
                badges[path] = badge
            }
            guard status.isDirty else { continue }
            var parent = path
            while parent != root {
                parent = (parent as NSString).deletingLastPathComponent
                if badges[parent] == .descendantDirty { break }
                if badges[parent] == nil || badges[parent] == .normal {
                    badges[parent] = .descendantDirty
                }
            }
        }
    }

    public func badge(for path: String) -> FinderBadgeKind? {
        badges[standardizedPath(path)]
    }

    public func badgeTargets(requested: Set<URL>, openFolders: Set<String>) -> Set<URL> {
        guard !openFolders.isEmpty else { return requested }
        // Finder can start requesting badges only for new items in an open folder.
        // Include the cached siblings and prefer Finder's URL for any requested directory.
        let requestedPaths = Set(requested.map(\.path))
        var targets = requested
        for path in badges.keys where !requestedPaths.contains(path) {
            if openFolders.contains((path as NSString).deletingLastPathComponent) {
                targets.insert(URL(fileURLWithPath: path, isDirectory: false))
            }
        }
        return targets
    }

    fileprivate func isDirty(_ path: String) -> Bool {
        guard let badge = badges[path] else { return false }
        return badge != .normal && badge != .unversioned
    }

    private func badgeKind(for status: VersionControlStatus) -> FinderBadgeKind? {
        switch status {
        case .modified, .missing, .replaced, .incomplete, .obstructed:
            return .modified
        case .added:
            return .added
        case .deleted:
            return .deleted
        case .conflicted:
            return .conflicted
        case .unversioned:
            return .unversioned
        case .normal:
            return .normal
        case .ignored, .external, .locked:
            return nil
        }
    }
}

public struct FinderBadgeResolver: Sendable {
    public init() {}

    public func assignments(
        for visiblePaths: [String],
        snapshot: BadgeSnapshot
    ) -> [FinderBadgeAssignment] {
        let index = FinderStatusIndex(snapshot: snapshot)
        return visiblePaths.compactMap { path in
            guard let kind = index.badge(for: path) else { return nil }
            return FinderBadgeAssignment(path: standardizedPath(path), kind: kind)
        }
    }
}

public struct FinderContextMenuBuilder: Sendable {
    public init() {
    }

    public func actions(
        for selectedPaths: [String],
        snapshot: BadgeSnapshot?,
        language: MacSVNLanguage = MacSVNLanguageStore().loadLanguage()
    ) -> [FinderMenuActionDescriptor] {
        actions(for: selectedPaths, index: snapshot.map(FinderStatusIndex.init), language: language)
    }

    public func actions(
        for selectedPaths: [String],
        index: FinderStatusIndex?,
        language: MacSVNLanguage
    ) -> [FinderMenuActionDescriptor] {
        let selection = Set(selectedPaths.map(standardizedPath))
        guard !selection.isEmpty else { return [] }

        let localizer = MacSVNLocalizer(language: language)
        let canCommit = selection.contains { index?.isDirty($0) == true }
        let canDiff = canCommit && selection.count <= 2

        var actions = [
            FinderMenuActionDescriptor(
                command: .updateWorkingCopy,
                title: localizer.title(for: .updateWorkingCopy)
            ),
        ]
        if selection.contains(where: { index?.badge(for: $0) == .unversioned }) {
            actions.append(FinderMenuActionDescriptor(
                command: .addSelected,
                title: localizer.title(for: .addSelected)
            ))
        }

        return actions + [
            FinderMenuActionDescriptor(
                command: .commitSelected,
                title: localizer.title(for: .commitSelected),
                isEnabled: canCommit
            ),
            FinderMenuActionDescriptor(
                command: .diffSelected,
                title: localizer.title(for: .diffSelected),
                isEnabled: canDiff
            ),
            FinderMenuActionDescriptor(
                command: .refreshNow,
                title: localizer.title(for: .refreshNow)
            ),
            FinderMenuActionDescriptor(
                command: .openInWorkbench,
                title: localizer.title(for: .openInWorkbench)
            ),
        ]
    }
}

func standardizedPath(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.path
}

func macSVNSharedAppSupportDirectory() -> URL? {
    MacSVNStorage.finderDirectory
}

public func macSVNDiagnosticLogURL(fileName: String) -> URL? {
    macSVNSharedAppSupportDirectory()?.appending(path: fileName)
}

private func userApplicationSupportDirectory(fileManager: FileManager = .default) -> URL {
    fileManager.homeDirectoryForCurrentUser
        .appending(path: "Library")
        .appending(path: "Application Support")
}

private func isRunningInsideExtension(bundle: Bundle = .main) -> Bool {
    bundle.bundleURL.pathExtension == "appex"
        || bundle.object(forInfoDictionaryKey: "NSExtension") != nil
}
