import CoreTypes
import Foundation
import SVNCore

public struct StatusCenterConfiguration: Sendable, Hashable, Codable {
    public var fullRefreshDebounceSeconds: Double
    public var changedPathBatchSize: Int
    public var badgeEntryLimit: Int
    public var maxConcurrentRoots: Int

    public init(
        fullRefreshDebounceSeconds: Double,
        changedPathBatchSize: Int,
        badgeEntryLimit: Int,
        maxConcurrentRoots: Int
    ) {
        self.fullRefreshDebounceSeconds = fullRefreshDebounceSeconds
        self.changedPathBatchSize = changedPathBatchSize
        self.badgeEntryLimit = badgeEntryLimit
        self.maxConcurrentRoots = maxConcurrentRoots
    }

    public static let recommended = StatusCenterConfiguration(
        fullRefreshDebounceSeconds: 0.75,
        changedPathBatchSize: 256,
        badgeEntryLimit: 4096,
        maxConcurrentRoots: 2
    )
}

public actor StatusCenter {
    private let client: SVNClient
    private let configuration: StatusCenterConfiguration
    private var snapshots: [String: BadgeSnapshot]

    public init(
        client: SVNClient,
        configuration: StatusCenterConfiguration = .recommended
    ) {
        self.client = client
        self.configuration = configuration
        self.snapshots = [:]
    }

    @discardableResult
    public func warmStatusIndex(
        for rootPath: String,
        changedPaths: [String] = [],
        badgeEntryLimit: Int? = nil,
        context: SVNCommandContext = .background
    ) async throws -> BadgeSnapshot {
        // Both kinds of refresh replace the whole snapshot, including confirmed clean files.
        let items = try await client.status(at: rootPath, options: .badges, context: context)

        let limit = badgeEntryLimit ?? configuration.badgeEntryLimit
        var entries: [String: VersionControlStatus] = [:]
        for item in items where item.isDirty {
            let badgeStatus = item.propertyModified && !item.status.isDirty ? VersionControlStatus.modified : item.status
            entries[item.path] = badgeStatus
            if entries.count >= limit {
                break
            }
        }
        // Changes take priority when a large checkout exceeds the cache limit.
        for status in [VersionControlStatus.unversioned, .normal] {
            for item in items where item.status == status && !item.isDirty {
                guard entries.count < limit else { break }
                entries[item.path] = status
            }
        }

        let snapshot = BadgeSnapshot(
            rootPath: rootPath,
            generatedAt: Date(),
            entries: entries
        )
        snapshots[rootPath] = snapshot
        return snapshot
    }

    public func snapshot(for rootPath: String) -> BadgeSnapshot? {
        snapshots[rootPath]
    }

    public func remember(snapshot: BadgeSnapshot) {
        snapshots[snapshot.rootPath] = snapshot
    }

    public func evict(rootPath: String) {
        snapshots.removeValue(forKey: rootPath)
    }
}

public extension StatusCenter {
    static func rustPhaseOne(
        repositoryRoot: String,
        statusConfiguration: StatusCenterConfiguration = .recommended,
        clientConfiguration: SVNClientConfiguration = .recommended,
        bridgeConfiguration: RustBridgeConfiguration? = nil
    ) -> StatusCenter {
        let resolvedBridge = bridgeConfiguration ?? .development(repositoryRoot: repositoryRoot)
        let client = RustCommandBridgeSVNClient(
            configuration: clientConfiguration,
            bridgeConfiguration: resolvedBridge
        )
        return StatusCenter(client: client, configuration: statusConfiguration)
    }
}
