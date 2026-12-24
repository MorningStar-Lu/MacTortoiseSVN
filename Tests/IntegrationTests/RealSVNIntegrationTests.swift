import CoreTypes
import Foundation
import StatusService
@testable import SVNCore
import Testing

private let tools = SVNToolchain()

@Suite(.enabled(if: tools.svn != nil && tools.svnadmin != nil, "Requires svn and svnadmin"))
struct RealSVNIntegrationTests {
    @Test func testStatusServiceRefreshesRealWorkingCopy() async throws {
        let packageRoot = packageRootURL()
        let fixture = try LocalSVNFixture()
        defer { fixture.cleanup() }

        let modifiedFile = fixture.workingCopyURL.appending(path: "README.md")
        let unversionedFile = fixture.workingCopyURL.appending(path: "notes.txt")
        let modifiedPath = modifiedFile.standardizedFileURL.path
        let unversionedPath = unversionedFile.standardizedFileURL.path
        try "hello from integration test\n".appendLine(to: modifiedFile)
        try "new file\n".write(to: unversionedFile, atomically: true, encoding: .utf8)

        let configuration = StatusServiceConfiguration(
            repositoryRoot: fixture.workingCopyURL.path,
            databaseURL: fixture.databaseURL,
            maxIncrementalDirtyPaths: 8,
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: packageRoot.path,
                preferBuiltBinary: false
            )
        )
        let host = try StatusServiceHost(
            configuration: configuration,
            watcher: NoOpWorkingCopyWatcher()
        )

        try await host.markDirty(
            rootPath: fixture.workingCopyURL.path,
            paths: [modifiedPath, unversionedPath]
        )
        let snapshot = try await host.refresh(rootPath: fixture.workingCopyURL.path)
        let cachedSnapshot = try await host.snapshot(for: fixture.workingCopyURL.path)

        #expect(snapshot.entries[modifiedPath] == .modified)
        #expect(snapshot.entries[unversionedPath] == .unversioned)
        #expect(snapshot.entries[fixture.workingCopyURL.path] == .normal)
        #expect(cachedSnapshot?.entries[modifiedPath] == .modified)
    }

    @Test func testRustBridgeCanAddAndCommitInRealWorkingCopy() async throws {
        let packageRoot = packageRootURL()
        let fixture = try LocalSVNFixture()
        defer { fixture.cleanup() }

        let workspace = SubversionWorkspaceOperator()
        let secondCopy = fixture.rootURL.appending(path: "第二个 工作副本")
        let checkout = try await workspace.checkout(
            repositoryURL: fixture.repositoryURL.absoluteString,
            destinationPath: secondCopy.path,
            context: .foreground
        )
        #expect(checkout.revision == 1)

        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: packageRoot.path,
                preferBuiltBinary: false
            )
        )

        let newFile = fixture.workingCopyURL.appending(path: "新增 文件.txt")
        let newFilePath = newFile.standardizedFileURL.path
        try "tracked\n".write(to: newFile, atomically: true, encoding: .utf8)

        let beforeAdd = try await client.status(
            at: fixture.workingCopyURL.path,
            options: .commitSheet,
            context: .foreground
        )
        #expect(status(for: newFilePath, in: beforeAdd) == .unversioned)

        try await client.add(
            paths: [newFilePath],
            depth: .files,
            force: false,
            context: .foreground
        )

        let afterAdd = try await client.status(
            at: fixture.workingCopyURL.path,
            options: .commitSheet,
            context: .foreground
        )
        #expect(status(for: newFilePath, in: afterAdd) == .added)

        let revision = try await client.commit(
            candidates: [
                CommitCandidate(path: newFilePath, status: .added, isExplicitlySelected: true),
            ],
            message: "添加文件",
            context: .foreground
        )
        #expect(revision >= 2)

        let afterCommit = try await client.status(
            at: fixture.workingCopyURL.path,
            options: .commitSheet,
            context: .foreground
        )
        #expect(afterCommit.first(where: { normalizedPath(for: $0.path) == newFilePath && $0.isDirty }) == nil)

        let update = try await workspace.update(rootPath: secondCopy.path, context: .foreground)
        #expect(update.resultingRevision == revision)
        let updatedFile = secondCopy.appending(path: newFile.lastPathComponent)
        #expect(try String(contentsOf: updatedFile, encoding: .utf8) == "tracked\n")
    }

    @Test func testRepositoryInspectorAndDiffInspectorSupportHistoryPreviewAndBaseExport() async throws {
        let fixture = try LocalSVNFixture()
        defer { fixture.cleanup() }

        let readmeURL = fixture.workingCopyURL.appending(path: "README.md")
        try "updated line\n".appendLine(to: readmeURL)
        try runTool(
            tools.svn,
            ["commit", fixture.workingCopyURL.path, "-m", "Update README"]
        )

        let repositoryInspector = SubversionRepositoryInspector()
        let diffInspector = SubversionDiffInspector()

        let history = try await repositoryInspector.recentHistory(
            at: fixture.workingCopyURL.path,
            limit: 2,
            context: .foreground
        )
        let latestRevision = try #require(history.first?.revision)
        #expect(latestRevision == 2)

        let revisionDiff = try await diffInspector.revisionDiff(
            at: fixture.workingCopyURL.path,
            revision: latestRevision,
            context: .foreground
        )
        #expect(revisionDiff.rawText.contains("updated line"))

        let preview = try await repositoryInspector.fileContents(
            url: fixture.repositoryURL.absoluteURL.absoluteString + "/README.md",
            context: .foreground
        )
        #expect(preview.text == "initial\nupdated line\n")

        let exportURL = fixture.rootURL.appending(path: "base-export")
        try await repositoryInspector.exportWorkingCopyBase(
            at: fixture.workingCopyURL.path,
            to: exportURL.path,
            context: .foreground
        )
        #expect(FileManager.default.fileExists(atPath: exportURL.appending(path: "README.md").path))
    }
}

private func status(for path: String, in items: [WorkingCopyItem]) -> VersionControlStatus? {
    items.first(where: { normalizedPath(for: $0.path) == path })?.status
}

private func normalizedPath(for path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.path
}

private struct LocalSVNFixture {
    let rootURL: URL
    let repositoryURL: URL
    let workingCopyURL: URL
    let databaseURL: URL

    init() throws {
        let baseURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appending(path: "MacTortoiseSVN-Integration")
            .appending(path: UUID().uuidString)
        let repositoryURL = baseURL.appending(path: "repo")
        let importURL = baseURL.appending(path: "import")
        let workingCopyURL = baseURL.appending(path: "工作 副本")
        let databaseURL = baseURL.appending(path: "status-cache.sqlite3")

        try FileManager.default.createDirectory(at: importURL, withIntermediateDirectories: true)
        try "initial\n".write(
            to: importURL.appending(path: "README.md"),
            atomically: true,
            encoding: .utf8
        )

        try runTool(tools.svnadmin, ["create", repositoryURL.path])
        let repositoryFileURL = repositoryURL.absoluteURL.absoluteString
        try runTool(
            tools.svn,
            ["import", importURL.path, repositoryFileURL, "-m", "Initial import"]
        )
        try runTool(
            tools.svn,
            ["checkout", repositoryFileURL, workingCopyURL.path]
        )

        self.rootURL = baseURL
        self.repositoryURL = repositoryURL
        self.workingCopyURL = workingCopyURL
        self.databaseURL = databaseURL
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private func packageRootURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func runTool(_ tool: String?, _ arguments: [String]) throws {
    let executable = try #require(tool)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    let stderr = Pipe()
    process.standardError = stderr
    try process.run()
    let errorOutput = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        throw NSError(
            domain: "RealSVNIntegrationTests",
            code: Int(process.terminationStatus),
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Command failed: \(executable) \(arguments.joined(separator: " "))\n\(errorOutput)"
            ]
        )
    }
}

private extension String {
    func appendLine(to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(utf8))
    }
}
