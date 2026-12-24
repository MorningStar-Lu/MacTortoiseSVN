import AppKit
import FinderSyncBridge
import Foundation

@main
struct MacSVNQuickActions {
    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        let command = parseCommand(from: arguments.first)
        let paths = Array(arguments.dropFirst()).map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        }

        let rootsStore = MacSVNMonitoredRootsStore()
        let rootPath = paths.lazy.compactMap { rootsStore.rootPath(containing: $0) }.first
            ?? paths.first.map { path in
                let url = URL(fileURLWithPath: path)
                return url.hasDirectoryPath ? path : url.deletingLastPathComponent().path
            }
            ?? rootsStore.loadRoots().first

        let workbenchCommand = MacSVNWorkbenchCommand(
            command: command,
            rootPath: rootPath,
            selectedPaths: paths
        )
        // Prefer the enclosing app when several builds are registered with Launch Services.
        let bundleID = "com.morningstar.MacTortoiseSVN"
        let appURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            .deletingLastPathComponent() // bin
            .deletingLastPathComponent() // Resources
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent()
        let workspace = NSWorkspace.shared
        let host = Bundle(url: appURL)?.bundleIdentifier == bundleID
            ? appURL : workspace.urlForApplication(withBundleIdentifier: bundleID)
        guard let host else {
            throw CocoaError(.fileNoSuchFile)
        }
        MacSVNWorkbenchCommandStore().saveCommand(workbenchCommand)
        // Reopening the bundle can re-register Finder Sync and interrupt badge delivery.
        if let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.bundleURL?.standardizedFileURL.path == host.standardizedFileURL.path }) {
            runningApp.activate(options: [.activateAllWindows])
            return
        }
        _ = try await workspace.openApplication(
            at: host,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    private static func parseCommand(from rawValue: String?) -> FinderMenuCommand {
        guard let rawValue else {
            return .openInWorkbench
        }

        switch rawValue.lowercased() {
        case "update", "pull", "updateworkingcopy", "update-working-copy":
            return .updateWorkingCopy
        case "commit", "commitselected", "commit-selected":
            return .commitSelected
        case "diff", "diffselected", "diff-selected":
            return .diffSelected
        case "refresh", "refreshnow", "refresh-now":
            return .refreshNow
        default:
            return .openInWorkbench
        }
    }
}
