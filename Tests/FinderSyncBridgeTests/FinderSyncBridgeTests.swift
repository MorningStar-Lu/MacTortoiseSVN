import CoreTypes
import FinderSyncBridge
import Foundation
import Testing

struct FinderSyncBridgeTests {
    @Test func testNewBadgeRequestKeepsCachedSiblingsInOpenFolder() {
        let snapshot = BadgeSnapshot(rootPath: "/repo", generatedAt: Date(), entries: [
            "/repo/正常.txt": .normal,
            "/repo/改动.txt": .conflicted,
            "/repo/new": .added,
            "/repo/new/nested": .added,
        ])
        let index = FinderStatusIndex(snapshot: snapshot)
        let folder = URL(fileURLWithPath: "/repo/new", isDirectory: true)
        let targets = index.badgeTargets(requested: [folder], openFolders: ["/repo"])
        #expect(targets.count == 3)
        #expect(targets.contains(folder))
        #expect(Set(targets.map(\.path)) == ["/repo/正常.txt", "/repo/改动.txt", "/repo/new"])
    }

    @Test func testFinderDistinguishesCleanUnversionedAndModifiedDescendants() {
        let snapshot = BadgeSnapshot(rootPath: "/repo", generatedAt: Date(), entries: [
            "/repo": .normal,
            "/repo/资料": .normal,
            "/repo/资料/已修改.txt": .modified,
            "/repo/正常.txt": .normal,
            "/repo/新文件.txt": .unversioned,
            "/repo/ignored": .ignored,
        ])
        let index = FinderStatusIndex(snapshot: snapshot)
        #expect(index.badge(for: "/repo") == .descendantDirty)
        #expect(index.badge(for: "/repo/资料") == .descendantDirty)
        #expect(index.badge(for: "/repo/正常.txt") == .normal)
        #expect(index.badge(for: "/repo/新文件.txt") == .unversioned)
        #expect(index.badge(for: "/repo/ignored") == nil)
        #expect(index.badge(for: "/repo/unknown") == nil)

        let actions = FinderContextMenuBuilder().actions(
            for: ["/repo/新文件.txt"], index: index, language: .simplifiedChinese
        )
        #expect(actions.first { $0.command == .addSelected }?.isEnabled == true)
        #expect(actions.first { $0.command == .commitSelected }?.isEnabled == false)
        #expect(actions.first { $0.command == .diffSelected }?.isEnabled == false)
    }

    @Test func testBadgeResolverReturnsDirectBadgeForDirtyFile() {
        let snapshot = BadgeSnapshot(
            rootPath: "/repo",
            generatedAt: Date(timeIntervalSince1970: 1),
            entries: [
                "/repo/README.md": .modified,
            ]
        )

        let assignments = FinderBadgeResolver().assignments(
            for: ["/repo/README.md"],
            snapshot: snapshot
        )

        #expect(assignments == [
            FinderBadgeAssignment(path: "/repo/README.md", kind: .modified),
        ])
    }

    @Test func testBadgeResolverPropagatesDirtyDescendantToVisibleDirectory() {
        let snapshot = BadgeSnapshot(
            rootPath: "/repo",
            generatedAt: Date(timeIntervalSince1970: 1),
            entries: [
                "/repo/Sources/App/main.swift": .modified,
            ]
        )

        let assignments = FinderBadgeResolver().assignments(
            for: ["/repo/Sources", "/repo/Docs"],
            snapshot: snapshot
        )

        #expect(assignments == [
            FinderBadgeAssignment(path: "/repo/Sources", kind: .descendantDirty),
        ])
    }

    @Test func testBadgeResolverMarksWorkingCopyRootWhenAnyEntryIsDirty() {
        let snapshot = BadgeSnapshot(
            rootPath: "/repo",
            generatedAt: Date(timeIntervalSince1970: 1),
            entries: [
                "/repo/README.md": .modified,
            ]
        )

        let assignments = FinderBadgeResolver().assignments(
            for: ["/repo"],
            snapshot: snapshot
        )

        #expect(assignments == [
            FinderBadgeAssignment(path: "/repo", kind: .descendantDirty),
        ])
    }

    @Test func testContextMenuBuilderIncludesCommitAndDiffForDirtySelection() {
        let snapshot = BadgeSnapshot(
            rootPath: "/repo",
            generatedAt: Date(timeIntervalSince1970: 1),
            entries: [
                "/repo/README.md": .modified,
            ]
        )

        let actions = FinderContextMenuBuilder().actions(
            for: ["/repo/README.md"],
            snapshot: snapshot
        )

        #expect(actions.map(\.command) == [
            .updateWorkingCopy,
            .commitSelected,
            .diffSelected,
            .refreshNow,
            .openInWorkbench,
        ])
    }

    @Test func testContextMenuBuilderShowsDisabledCommitAndDiffForCleanSelection() {
        let actions = FinderContextMenuBuilder().actions(
            for: ["/repo/Clean.txt"],
            snapshot: nil
        )

        #expect(actions.map(\.command) == [
            .updateWorkingCopy,
            .commitSelected,
            .diffSelected,
            .refreshNow,
            .openInWorkbench,
        ])
        #expect(actions.map(\.isEnabled) == [
            true,
            false,
            false,
            true,
            true,
        ])
    }

    @Test func testContextMenuBuilderEnablesCommitForDirtyDescendantInsideSelectedFolder() {
        let snapshot = BadgeSnapshot(
            rootPath: "/repo",
            generatedAt: Date(timeIntervalSince1970: 1),
            entries: [
                "/repo/Sources/App/main.swift": .modified,
            ]
        )

        let actions = FinderContextMenuBuilder().actions(
            for: ["/repo/Sources"],
            snapshot: snapshot
        )

        #expect(actions.map(\.isEnabled) == [
            true,
            true,
            true,
            true,
            true,
        ])
    }

    @Test func testContextMenuBuilderCanLocalizeChineseTitles() {
        let snapshot = BadgeSnapshot(
            rootPath: "/repo",
            generatedAt: Date(timeIntervalSince1970: 1),
            entries: [
                "/repo/README.md": .modified,
            ]
        )

        let actions = FinderContextMenuBuilder().actions(
            for: ["/repo/README.md"],
            snapshot: snapshot,
            language: .simplifiedChinese
        )

        #expect(actions.map(\.title) == [
            "拉取",
            "提交所选...",
            "比较所选",
            "刷新缓存状态",
            "在 MacTortoiseSVN 中打开",
        ])
    }

    @Test func testWorkbenchCommandNormalizesRootAndSelectedPaths() {
        let command = MacSVNWorkbenchCommand(
            id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            issuedAt: Date(timeIntervalSince1970: 123),
            command: .commitSelected,
            rootPath: "/repo/../repo/project",
            selectedPaths: [
                "/repo/project/src/../src/main.swift",
                "/repo/project/src/main.swift",
            ]
        )

        #expect(command.rootPath == "/repo/project")
        #expect(command.selectedPaths == [
            "/repo/project/src/main.swift",
        ])
    }
}
