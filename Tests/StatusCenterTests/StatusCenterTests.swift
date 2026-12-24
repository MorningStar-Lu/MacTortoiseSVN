import CoreTypes
import StatusCenter
import SVNCore
import Testing

private actor MockSVNClient: SVNClient {
    let items: [WorkingCopyItem]

    init(items: [WorkingCopyItem]) {
        self.items = items
    }

    func status(
        at rootPath: String,
        options: StatusQueryOptions,
        context: SVNCommandContext
    ) async throws -> [WorkingCopyItem] {
        items
    }

    func commit(
        candidates: [CommitCandidate],
        message: String,
        context: SVNCommandContext
    ) async throws -> Int64 {
        1
    }

    func add(
        paths: [String],
        depth: SVNDepth,
        force: Bool,
        context: SVNCommandContext
    ) async throws {
    }

    func shelve(
        paths: [String],
        name: String,
        context: SVNCommandContext
    ) async throws {
    }

    func unshelve(
        name: String,
        context: SVNCommandContext
    ) async throws {
    }

    func log(
        path: String,
        revision: Int64,
        limit: Int,
        context: SVNCommandContext
    ) async throws -> [SVNHistoryEntry] {
        []
    }
}

struct StatusCenterTests {
    @Test func testWarmStatusIndexIncludesCleanAndExcludesIgnoredEntries() async throws {
        let client = MockSVNClient(
            items: [
                WorkingCopyItem(path: "/repo/README.md", isDirectory: false, status: .modified),
                WorkingCopyItem(path: "/repo/Docs", isDirectory: true, status: .normal),
                WorkingCopyItem(path: "/repo/ignored.tmp", isDirectory: false, status: .ignored),
            ]
        )

        let center = StatusCenter(client: client, configuration: .recommended)
        let snapshot = try await center.warmStatusIndex(for: "/repo")

        #expect(snapshot.entries.count == 2)
        #expect(snapshot.entries["/repo/README.md"] == .modified)
        #expect(snapshot.entries["/repo/Docs"] == .normal)
    }

    @Test func testWarmStatusIndexTreatsPropertyOnlyChangesAsModifiedBadges() async throws {
        let client = MockSVNClient(
            items: [
                WorkingCopyItem(
                    path: "/repo/project.xcodeproj",
                    isDirectory: true,
                    status: .normal,
                    propertyModified: true
                ),
            ]
        )

        let center = StatusCenter(client: client, configuration: .recommended)
        let snapshot = try await center.warmStatusIndex(for: "/repo")

        #expect(snapshot.entries.count == 1)
        #expect(snapshot.entries["/repo/project.xcodeproj"] == .modified)
    }
}
