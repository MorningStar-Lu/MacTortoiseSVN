import Foundation

public enum MacSVNStorage {
    public static let groupIdentifier = "group.com.morningstar.MacTortoiseSVN"

    // Local builds have no provisioning profile for an App Group. Keep their
    // Finder exchange files separate from private workbench data and bookmarks.
    #if MACSVN_LOCAL_BUILD
    public static let groupContainer: URL? = nil
    public static let finderDirectory: URL = {
        // A sandboxed extension's homeDirectoryForCurrentUser points inside its container.
        let home: URL
        if let record = getpwuid(getuid()) {
            home = URL(fileURLWithPath: String(cString: record.pointee.pw_dir), isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser
        }
        return home.appending(path: "Library/Application Support/MacTortoiseSVN/FinderSync")
    }()
    #else
    public static let groupContainer = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: groupIdentifier
    )
    public static let finderDirectory = applicationDirectory
    #endif

    public static let applicationDirectory = (groupContainer
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory).appending(path: "MacTortoiseSVN")
}
