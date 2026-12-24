import Foundation

public enum SVNLoginPrompt: Equatable, Sendable {
    case certificate(details: String)
    case username
    case password(username: String)
}

public enum SVNLoginError: Error {
    case unsupportedAddress
    case unsupportedPrompt
    case accessNotSaved
    case failed
}

public enum SVNLoginReply: Sendable {
    case verifiedCertificate
    case input(String)
}

public typealias SVNLoginHandler = @MainActor @Sendable (SVNLoginPrompt) -> SVNLoginReply?

// Only this explicit, read-only request enables SVN's interactive Keychain provider.
// Subsequent commands use the same signed executable and SVN authentication cache.
public enum SVNRepositoryLogin {
    public static func connect(
        to repositoryURL: String,
        username: String? = nil,
        prompt: @escaping SVNLoginHandler
    ) async throws -> Int64 {
        guard let address = URLComponents(string: repositoryURL),
              address.scheme == "https", let host = address.host, !host.isEmpty,
              address.user == nil, address.password == nil,
              address.query == nil, address.fragment == nil else {
            throw SVNLoginError.unsupportedAddress
        }

        let target = repositoryURL.contains("@") ? repositoryURL + "@" : repositoryURL
        let info = ["info", "--show-item", "revision"]
        var arguments = info + [
            "--force-interactive",
            "--config-option", "servers:global:store-plaintext-passwords=no",
            "--config-option", "config:auth:password-stores=keychain",
        ]
        if let username, !username.isEmpty {
            arguments += ["--username", username]
        }
        arguments += ["--", target]
        let result = try await SVNProcess.run(
            arguments: arguments, workingDirectory: nil,
            login: SVNLoginInteraction(host: host, port: address.port ?? 443, prompt: prompt)
        )
        guard result.exitCode == 0 else {
            // Interactive output may contain an account name or certificate data.
            if let failure = SVNConnectionFailure(stderr: result.stderr) { throw failure }
            throw SVNLoginError.failed
        }
        // A one-time Keychain grant can work for this process only. Verify that
        // the next process (e.g. Finder Update) can use the saved authorization.
        let check = try await SVNProcess.run(
            arguments: info + ["--non-interactive", "--", target], workingDirectory: nil
        )
        if let failure = SVNConnectionFailure(stderr: check.stderr) {
            if failure.reason == .authentication { throw SVNLoginError.accessNotSaved }
            throw failure
        }
        guard check.exitCode == 0,
              let revision = Int64(check.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw SVNLoginError.failed
        }
        return revision
    }
}

struct SVNLoginInteraction: Sendable {
    let host: String
    let port: Int
    let prompt: SVNLoginHandler

    // The bundled CLI uses English prompts. Its questions have no trailing newline.
    // Wait for the complete question, including when writes to stderr are fragmented.
    static func question(in text: String) throws -> SVNLoginPrompt? {
        let certificateQuestion = "(R)eject, accept (t)emporarily or accept (p)ermanently? "
        if let start = text.range(of: "Error validating server certificate for '") {
            guard text.hasSuffix(certificateQuestion) else {
                if text.hasSuffix("(R)eject or accept (t)emporarily? ") {
                    throw SVNLoginError.unsupportedPrompt
                }
                return nil
            }
            let details = text[start.lowerBound...].dropLast(certificateQuestion.count)
            guard details.contains("\n - Fingerprint: ") else { throw SVNLoginError.unsupportedPrompt }
            return .certificate(details: String(details))
        }
        let line = text.split(separator: "\n").last ?? ""
        if line == "Username: " { return .username }
        let prefix = "Password for '"
        if line.hasPrefix(prefix), line.hasSuffix("': ") {
            return .password(username: String(line.dropFirst(prefix.count).dropLast(3)))
        }
        if line == "Client certificate filename: "
            || (line.hasPrefix("Passphrase for '") && line.hasSuffix("': "))
            || line.hasSuffix("(yes/no)? ") {
            throw SVNLoginError.unsupportedPrompt
        }
        return nil
    }

    private func matchesServer(_ url: String) -> Bool {
        guard let address = URLComponents(string: url) else { return false }
        return address.scheme == "https" && address.host?.lowercased() == host.lowercased()
            && (address.port ?? 443) == port
    }

    func respond(to output: FileHandle, via input: FileHandle) async throws -> Data {
        defer {
            try? input.close()
            try? output.close()
        }
        var pending = Data()
        var expectingPassword = false
        for try await byte in output.bytes {
            pending.append(byte)
            guard pending.count <= 65_536 else { throw SVNLoginError.unsupportedPrompt }
            guard byte == 32 else { continue }
            let text = String(decoding: pending, as: UTF8.self)
            guard let question = try Self.question(in: text) else { continue }
            // Never label a redirected challenge with the original repository's host.
            switch question {
            case .certificate(let details):
                guard let url = details.split(separator: "'").dropFirst().first,
                      matchesServer(String(url)) else { throw SVNLoginError.unsupportedAddress }
            case .password where expectingPassword && !text.contains("\n"):
                break
            case .username, .password:
                guard let realm = text.range(of: "Authentication realm: <", options: .backwards),
                      let end = text[realm.upperBound...].firstIndex(of: ">"),
                      matchesServer(String(text[realm.upperBound..<end])) else {
                    throw SVNLoginError.unsupportedAddress
                }
            }
            expectingPassword = question == .username
            guard let reply = await prompt(question) else { throw CancellationError() }
            let answer: String
            switch (question, reply) {
            case (.certificate, .verifiedCertificate):
                answer = "p"
            case (.username, .input(let text)), (.password, .input(let text)):
                guard !text.isEmpty, !text.contains(where: \.isNewline), !text.utf8.contains(0) else {
                    throw CancellationError()
                }
                answer = text
            default:
                throw SVNLoginError.unsupportedPrompt
            }
            pending.removeAll(keepingCapacity: true)
            try input.write(contentsOf: Data((answer + "\n").utf8))
        }
        return pending
    }
}
