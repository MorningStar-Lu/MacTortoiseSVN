import Foundation

public struct SVNConnectionFailure: Error, Sendable {
    public enum Reason: String, Sendable {
        case tls = "E120171"
        case certificate = "E230001"
        case authentication = "E215004"
    }

    public let reason: Reason
    public let endpoint: String?

    public init?(error: Error) {
        switch error {
        case let failure as SVNConnectionFailure:
            self = failure
        case let SubversionRepositoryInspectorError.commandFailed(_, _, message),
             let SubversionDiffInspectorError.commandFailed(_, _, message),
             let RustBridgeError.commandFailed(_, _, _, message):
            self.init(stderr: message)
        default:
            return nil
        }
    }

    public init?(stderr: String) {
        // E170013 is shared by many connection errors. Match the specific cause.
        if stderr.contains("svn: E230001:") {
            reason = .certificate
        } else if stderr.contains("svn: E215004:") {
            reason = .authentication
        } else if stderr.contains("svn: E120171:") {
            reason = .tls
        } else {
            return nil
        }
        // Report only the server. Repository URLs can include credentials or private paths.
        let url = stderr.split(separator: "'").first { $0.hasPrefix("https://") }
        if let url, let parts = URLComponents(string: String(url)), let host = parts.host {
            endpoint = host + (parts.port.map { ":\($0)" } ?? "")
        } else {
            endpoint = nil
        }
    }
}

struct SVNToolchain {
    private static let preferredPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/opt/local/bin",
        "/Applications/Xcode.app/Contents/Developer/usr/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin",
    ]

    private let environment: [String: String]
    let searchPaths: [String]

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
        let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        searchPaths = (Self.preferredPaths + paths).filter {
            $0.hasPrefix("/") && seen.insert($0).inserted
        }
    }

    var cargo: String? {
        let cargoHome = environment["CARGO_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cargo").path
        let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return executable("cargo", in: paths + ["\(cargoHome)/bin"] + Self.preferredPaths)
    }

    var svn: String? {
        if let override = environment["MACSVN_SVN_BINARY"], isExecutable(override) {
            return override
        }
        return executable("svn", in: subversionPaths)
    }

    var svnadmin: String? {
        var paths = subversionPaths
        if let svn {
            paths.insert((svn as NSString).deletingLastPathComponent, at: 0)
        }
        return executable("svnadmin", in: paths)
    }

    private var subversionPaths: [String] {
        var paths = [String]()
        // The XPC service and the workbench share one signed copy of svn.
        var bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "xpc" {
            bundle = bundle.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        if bundle.pathExtension == "app" {
            paths.append(bundle.appending(path: "Contents/Resources/bin").path)
        }
        paths.append(contentsOf: searchPaths)
        if let developerDir = environment["DEVELOPER_DIR"] {
            paths.append("\(developerDir)/usr/bin")
        }
        return paths
    }

    private func executable(_ name: String, in paths: [String]) -> String? {
        paths.lazy.map { "\($0)/\(name)" }.first(where: isExecutable)
    }

    private func isExecutable(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return path.hasPrefix("/")
            && FileManager.default.fileExists(atPath: path, isDirectory: &directory)
            && !directory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}

enum SVNProcess {
    // Resolve svn before changing directories so the selected working copy cannot shadow it.
    static func run(
        bridgeExecutable: String? = nil,
        arguments: [String],
        workingDirectory: String?,
        login: SVNLoginInteraction? = nil
    ) async throws -> SubversionCLIInvocationResult {
        var environment = ProcessInfo.processInfo.environment
        let tools = SVNToolchain(environment: environment)
        guard let svn = tools.svn else {
            throw RustBridgeError.unsupportedOperation(
                "Subversion (svn) not found. Install Subversion or set MACSVN_SVN_BINARY to its absolute path."
            )
        }
        environment["MACSVN_SVN_BINARY"] = svn
        environment["PATH"] = tools.searchPaths.joined(separator: ":")
        // SVN's human-readable revision messages are parsed by both backends.
        environment["LC_ALL"] = "en_US.UTF-8"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: bridgeExecutable ?? svn)
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let input = login.map { _ in Pipe() }
        if let input {
            process.standardInput = input
        }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let exitObserver = SVNProcessExitStatusObserver()
        exitObserver.install(on: process)

        try process.run()
        async let stdoutData = readDataToEnd(from: stdoutPipe.fileHandleForReading)
        let resolvedStderrData: Data
        if let login, let input {
            do {
                resolvedStderrData = try await login.respond(
                    to: stderrPipe.fileHandleForReading,
                    via: input.fileHandleForWriting
                )
            } catch {
                if process.isRunning { process.terminate() }
                _ = await exitObserver.waitForExit()
                throw error
            }
        } else {
            resolvedStderrData = await readDataToEnd(from: stderrPipe.fileHandleForReading)
        }
        let resolvedStdoutData = await stdoutData
        let status = await exitObserver.waitForExit()
        process.terminationHandler = nil

        return SubversionCLIInvocationResult(
            stdout: String(decoding: resolvedStdoutData, as: UTF8.self),
            stderr: String(decoding: resolvedStderrData, as: UTF8.self),
            exitCode: status,
            stdoutData: resolvedStdoutData,
            stderrData: resolvedStderrData
        )
    }

    private static func readDataToEnd(from handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let data = handle.readDataToEndOfFile()
                try? handle.close()
                continuation.resume(returning: data)
            }
        }
    }
}

private final class SVNProcessExitStatusObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Never>?
    private var exitCode: Int32?

    func install(on process: Process) {
        process.terminationHandler = { [weak self] process in
            self?.finish(with: process.terminationStatus)
        }
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let exitCode {
                lock.unlock()
                continuation.resume(returning: exitCode)
                return
            }

            self.continuation = continuation
            lock.unlock()
        }
    }

    private func finish(with exitCode: Int32) {
        lock.lock()
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: exitCode)
            return
        }

        self.exitCode = exitCode
        lock.unlock()
    }
}
