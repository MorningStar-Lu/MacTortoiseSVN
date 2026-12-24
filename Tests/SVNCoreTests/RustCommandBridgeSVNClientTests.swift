@testable import SVNCore
import CoreTypes
import Foundation
import StatusCenter
import Testing

actor RecordingRunner: RustBridgeCommandRunning {
    private var results: [RustBridgeInvocationResult]
    private var recordedRequests: [RustBridgeInvocationRequest] = []

    init(results: [RustBridgeInvocationResult]) {
        self.results = results
    }

    func run(_ request: RustBridgeInvocationRequest) async throws -> RustBridgeInvocationResult {
        recordedRequests.append(request)
        guard !results.isEmpty else {
            return RustBridgeInvocationResult(stdout: "", stderr: "no mocked result", exitCode: 1)
        }

        return results.removeFirst()
    }

    func requests() -> [RustBridgeInvocationRequest] {
        recordedRequests
    }
}

struct RustCommandBridgeSVNClientTests {
    @Test func testExtendedExecutablePathPrependsPreferredToolLocationsWithoutDuplicates() {
        let tools = SVNToolchain(environment: [
            "PATH": "/usr/bin:/custom/bin:/opt/homebrew/bin:.:relative/bin::",
        ])

        #expect(tools.searchPaths == [
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin",
            "/Applications/Xcode.app/Contents/Developer/usr/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/custom/bin",
        ])
    }

    @Test func testToolOverridesWithMinimalPath() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bin = directory.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cargo = bin.appending(path: "cargo")
        let svn = bin.appending(path: "自定义 svn")
        for url in [cargo, svn] {
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: "/usr/bin/true")
        }
        let tools = SVNToolchain(environment: [
            "PATH": "/usr/bin:/bin",
            "CARGO_HOME": directory.path,
            "MACSVN_SVN_BINARY": svn.path,
        ])
        #expect(tools.cargo == cargo.path)
        #expect(tools.svn == svn.path)
    }

    @Test func testBadgeStatusRequestsNormalAndUnversionedEntries() async throws {
        let json = """
        {"kind":"snapshot","root":"/repo","entries":[{"path":"/repo/README.md","status":"modified","props_modified":false,"is_directory":false},{"path":"/repo/project.xcodeproj","status":"normal","props_modified":true,"is_directory":true}]}
        """
        let runner = RecordingRunner(
            results: [
                RustBridgeInvocationResult(stdout: json, stderr: "", exitCode: 0),
            ]
        )
        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: "/repo",
                preferBuiltBinary: false
            ),
            runner: runner
        )
        let center = StatusCenter(client: client, configuration: .recommended)

        let snapshot = try await center.warmStatusIndex(for: "/repo")
        let requests = await runner.requests()

        #expect(snapshot.entries["/repo/README.md"] == .modified)
        #expect(snapshot.entries["/repo/project.xcodeproj"] == .modified)
        #expect(requests.count == 1)
        #expect(requests[0].arguments.contains("bridge-status"))
        #expect(requests[0].arguments.contains("--include-normal"))
        #expect(requests[0].arguments.contains("--include-unversioned"))
    }

    @Test func testCommitSheetStatusUsesRawStatusBridge() async throws {
        let json = """
        {"kind":"status","root":"/repo","entries":[{"path":"/repo/new-file.txt","status":"unversioned","props_modified":false,"is_directory":false}]}
        """
        let runner = RecordingRunner(
            results: [
                RustBridgeInvocationResult(stdout: json, stderr: "", exitCode: 0),
            ]
        )
        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: "/repo",
                preferBuiltBinary: false
            ),
            runner: runner
        )

        let items = try await client.status(at: "/repo", options: .commitSheet, context: .foreground)
        let requests = await runner.requests()

        #expect(items.count == 1)
        #expect(items[0].status == .unversioned)
        #expect(requests[0].arguments.contains("bridge-status"))
    }

    @Test func testAddUsesBridgeAddCommand() async throws {
        let json = """
        {"kind":"add","path_count":1}
        """
        let runner = RecordingRunner(
            results: [
                RustBridgeInvocationResult(stdout: json, stderr: "", exitCode: 0),
            ]
        )
        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: "/repo",
                preferBuiltBinary: false
            ),
            runner: runner
        )

        try await client.add(
            paths: ["/repo/new-file.txt"],
            depth: .files,
            force: false,
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(requests.count == 1)
        #expect(requests[0].arguments.contains("bridge-add"))
        #expect(requests[0].arguments.contains("--path"))
        #expect(requests[0].arguments.contains("--depth"))
        #expect(requests[0].arguments.contains("files"))
    }

    @Test func testCommitUsesBridgeCommitCommandAndReturnsRevision() async throws {
        let json = """
        {"kind":"commit","revision":42}
        """
        let runner = RecordingRunner(
            results: [
                RustBridgeInvocationResult(stdout: json, stderr: "", exitCode: 0),
            ]
        )
        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: "/repo",
                preferBuiltBinary: false
            ),
            runner: runner
        )

        let revision = try await client.commit(
            candidates: [
                CommitCandidate(path: "/repo/new-file.txt", status: .added, isExplicitlySelected: true),
            ],
            message: "Add new file",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(revision == 42)
        #expect(requests.count == 1)
        #expect(requests[0].arguments.contains("bridge-commit"))
        #expect(requests[0].arguments.contains("--message"))
        #expect(requests[0].arguments.contains("Add new file"))
    }

    @Test func testShelveUsesSubversionShelveCommand() async throws {
        let rustRunner = RecordingRunner(results: [])
        let svnRunner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: "/repo",
                preferBuiltBinary: false
            ),
            rustBridgeRunner: rustRunner,
            subversionCLIRunner: svnRunner
        )

        try await client.shelve(
            paths: ["/repo/README.md"],
            name: "shelf-a",
            context: .foreground
        )
        let requests = await svnRunner.requests()

        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["shelve", "--", "shelf-a", "/repo/README.md"])
    }

    @Test func testUnshelveUsesSubversionUnshelveCommand() async throws {
        let rustRunner = RecordingRunner(results: [])
        let svnRunner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let client = RustCommandBridgeSVNClient(
            bridgeConfiguration: RustBridgeConfiguration(
                repositoryRoot: "/repo",
                preferBuiltBinary: false
            ),
            rustBridgeRunner: rustRunner,
            subversionCLIRunner: svnRunner
        )

        try await client.unshelve(name: "shelf-a", context: .foreground)
        let requests = await svnRunner.requests()

        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["unshelve", "--", "shelf-a"])
    }
}
