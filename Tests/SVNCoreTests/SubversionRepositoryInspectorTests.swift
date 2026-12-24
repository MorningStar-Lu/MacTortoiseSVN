@testable import SVNCore
import Foundation
import Testing

actor RecordingSubversionRunner: SubversionCommandRunning {
    private var results: [SubversionCLIInvocationResult]
    private var recordedRequests: [SubversionCLIInvocationRequest] = []

    init(results: [SubversionCLIInvocationResult]) {
        self.results = results
    }

    func run(_ request: SubversionCLIInvocationRequest) async throws -> SubversionCLIInvocationResult {
        recordedRequests.append(request)
        guard !results.isEmpty else {
            return SubversionCLIInvocationResult(stdout: "", stderr: "no mocked result", exitCode: 1)
        }

        return results.removeFirst()
    }

    func requests() -> [SubversionCLIInvocationRequest] {
        recordedRequests
    }
}

struct SubversionRepositoryInspectorTests {
    @Test func testLoginWaitsForCompleteSVNPromptAndIncludesCertificateDetails() throws {
        let details = "Error validating server certificate for 'https://example.test:443':\n - Fingerprint: AA:BB\n"
        let question = "(R)eject, accept (t)emporarily or accept (p)ermanently? "
        #expect(try SVNLoginInteraction.question(in: details + question.dropLast()) == nil)
        #expect(try SVNLoginInteraction.question(in: details + question) == .certificate(details: details))
        #expect(try SVNLoginInteraction.question(in: "Authentication realm: <https://example.test>\nUsername: ") == .username)
        #expect(try SVNLoginInteraction.question(in: "Password for 'alice': ") == .password(username: "alice"))
        #expect(throws: SVNLoginError.self) {
            try SVNLoginInteraction.question(in: "Store password unencrypted (yes/no)? ")
        }
    }

    @Test func testLoginCancellationClosesInputWithoutAcceptingCertificate() async throws {
        let output = Pipe()
        let input = Pipe()
        let question = """
        Error validating server certificate for 'https://example.test:443':
         - Fingerprint: AA:BB
        (R)eject, accept (t)emporarily or accept (p)ermanently?
        """ + " "
        try output.fileHandleForWriting.write(contentsOf: Data(question.utf8))
        try output.fileHandleForWriting.close()
        let login = SVNLoginInteraction(host: "example.test", port: 443) { _ in nil }
        await #expect(throws: CancellationError.self) {
            try await login.respond(to: output.fileHandleForReading, via: input.fileHandleForWriting)
        }
        #expect(input.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test func testLoginKeepsAccountInputOutOfDiagnostics() async throws {
        let output = Pipe()
        let input = Pipe()
        let questions = "Authentication realm: <https://example.test:443>\nUsername: Password for 'alice': "
        try output.fileHandleForWriting.write(contentsOf: Data(questions.utf8))
        try output.fileHandleForWriting.close()
        let login = SVNLoginInteraction(host: "example.test", port: 443) { question in
            switch question {
            case .username: return .input("alice")
            case .password: return .input("mock input")
            case .certificate: return nil
            }
        }
        let diagnostics = try await login.respond(to: output.fileHandleForReading, via: input.fileHandleForWriting)
        #expect(diagnostics.isEmpty)
        #expect(input.fileHandleForReading.readDataToEndOfFile() == Data("alice\nmock input\n".utf8))
    }

    @Test func testLoginRejectsAnUnexpectedAuthenticationPortBeforeAskingForInput() async throws {
        let output = Pipe()
        let input = Pipe()
        let question = "Authentication realm: <https://example.test:443> repository\nPassword for 'alice': "
        try output.fileHandleForWriting.write(contentsOf: Data(question.utf8))
        try output.fileHandleForWriting.close()
        let login = SVNLoginInteraction(host: "example.test", port: 9000) { _ in
            Issue.record("Unexpected authentication realm")
            return nil
        }
        await #expect(throws: SVNLoginError.self) {
            try await login.respond(to: output.fileHandleForReading, via: input.fileHandleForWriting)
        }
        #expect(input.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test func testSummaryParsesRepositoryMetadataFromInfoXML() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <info>
          <entry
             kind="dir"
             path="."
             revision="128">
            <url>https://svn.example.com/repos/project/trunk</url>
            <repository>
              <root>https://svn.example.com/repos/project</root>
              <uuid>1234-5678</uuid>
            </repository>
            <wc-info>
              <wcroot-abspath>/repo/project</wcroot-abspath>
            </wc-info>
            <commit revision="127">
              <author>alice</author>
              <date>2026-04-22T10:15:30.000000Z</date>
            </commit>
          </entry>
        </info>
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: xml, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let summary = try await inspector.summary(at: "/repo/project", context: .foreground)
        let requests = await runner.requests()

        #expect(summary.workingCopyRoot == "/repo/project")
        #expect(summary.repositoryURL == "https://svn.example.com/repos/project/trunk")
        #expect(summary.repositoryRootURL == "https://svn.example.com/repos/project")
        #expect(summary.revision == 128)
        #expect(summary.lastChangedRevision == 127)
        #expect(summary.lastChangedAuthor == "alice")
        #expect(summary.workingCopyUUID == "1234-5678")
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["info", "--xml", "--", "/repo/project"])
    }

    @Test func testRecentHistoryParsesLogEntriesFromXML() async throws {
        let infoXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <info>
          <entry
             kind="dir"
             path="."
             revision="128">
            <url>https://svn.example.com/repos/project/trunk</url>
            <repository>
              <root>https://svn.example.com/repos/project</root>
              <uuid>1234-5678</uuid>
            </repository>
            <wc-info>
              <wcroot-abspath>/repo/project</wcroot-abspath>
            </wc-info>
            <commit revision="127">
              <author>alice</author>
              <date>2026-04-22T10:15:30.000000Z</date>
            </commit>
          </entry>
        </info>
        """
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <log>
          <logentry revision="128">
            <author>alice</author>
            <date>2026-04-22T10:15:30.000000Z</date>
            <msg>Fix finder menu dispatch</msg>
          </logentry>
          <logentry revision="127">
            <author>bob</author>
            <date>2026-04-21T08:00:00Z</date>
            <msg></msg>
          </logentry>
        </log>
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: infoXML, stderr: "", exitCode: 0),
                SubversionCLIInvocationResult(stdout: xml, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let entries = try await inspector.recentHistory(
            at: "/repo/project",
            limit: 2,
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(entries.count == 2)
        #expect(entries[0].revision == 128)
        #expect(entries[0].author == "alice")
        #expect(entries[0].message == "Fix finder menu dispatch")
        #expect(entries[1].revision == 127)
        #expect(entries[1].author == "bob")
        #expect(entries[1].message == "")
        #expect(requests.count == 2)
        #expect(requests[0].arguments == ["info", "--xml", "--", "/repo/project"])
        #expect(
            requests[1].arguments ==
            ["log", "--xml", "-l", "2", "--", "https://svn.example.com/repos/project/trunk"]
        )
        #expect(requests[1].workingDirectory == "/repo/project")
    }

    @Test func testRecentHistoryUsesRepositoryURLDirectlyWhenCallerProvidesURL() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <log>
          <logentry revision="5">
            <author>alice</author>
            <date>2026-04-22T10:15:30.000000Z</date>
            <msg>Repository update</msg>
          </logentry>
        </log>
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: xml, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let entries = try await inspector.recentHistory(
            at: "https://svn.example.com/repos/project/trunk",
            limit: 1,
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(entries.count == 1)
        #expect(entries[0].revision == 5)
        #expect(requests.count == 1)
        #expect(
            requests[0].arguments ==
            ["log", "--xml", "-l", "1", "--", "https://svn.example.com/repos/project/trunk"]
        )
        #expect(requests[0].workingDirectory == nil)
    }

    @Test func testLogDetailParsesChangedPathsFromVerboseXML() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <log>
          <logentry revision="128">
            <author>alice</author>
            <date>2026-04-22T10:15:30.000000Z</date>
            <paths>
              <path prop-mods="false" text-mods="true" kind="file" action="M">/trunk/README.md</path>
              <path prop-mods="false" text-mods="false" kind="dir" action="A">/branches/release</path>
            </paths>
            <msg>Prepare release</msg>
          </logentry>
        </log>
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: xml, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let detail = try await inspector.logDetail(
            at: "/repo/project",
            revision: 128,
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(detail.entry.revision == 128)
        #expect(detail.entry.author == "alice")
        #expect(detail.entry.message == "Prepare release")
        #expect(detail.changedPaths.count == 2)
        #expect(detail.changedPaths[0].path == "/trunk/README.md")
        #expect(detail.changedPaths[0].action == "M")
        #expect(detail.changedPaths[0].kind == "file")
        #expect(detail.changedPaths[0].textModified == true)
        #expect(detail.changedPaths[0].propertyModified == false)
        #expect(detail.changedPaths[1].path == "/branches/release")
        #expect(detail.changedPaths[1].action == "A")
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["log", "--xml", "-v", "-r", "128", "--", "/repo/project"])
    }

    @Test func testBrowseParsesRepositoryListingFromXML() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <lists>
          <list path="https://svn.example.com/repos/project/trunk">
            <entry kind="dir">
              <name>docs</name>
              <commit revision="120">
                <author>alice</author>
                <date>2026-04-20T10:15:30.000000Z</date>
              </commit>
            </entry>
            <entry kind="file">
              <name>README.md</name>
              <size>128</size>
              <commit revision="128">
                <author>bob</author>
                <date>2026-04-22T10:15:30.000000Z</date>
              </commit>
            </entry>
          </list>
        </lists>
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: xml, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let listing = try await inspector.browse(
            url: "https://svn.example.com/repos/project/trunk",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(listing.baseURL == "https://svn.example.com/repos/project/trunk")
        #expect(listing.entries.count == 2)
        #expect(listing.entries[0].isDirectory)
        #expect(listing.entries[0].name == "docs")
        #expect(listing.entries[0].fullURL == "https://svn.example.com/repos/project/trunk/docs/")
        #expect(!listing.entries[1].isDirectory)
        #expect(listing.entries[1].name == "README.md")
        #expect(listing.entries[1].size == 128)
        #expect(listing.entries[1].author == "bob")
        #expect(listing.entries[1].fullURL == "https://svn.example.com/repos/project/trunk/README.md")
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["list", "--xml", "--", "https://svn.example.com/repos/project/trunk"])
    }

    @Test func testFileContentsUsesCatForRepositoryURL() async throws {
        let content = "# Readme\nhello\n"
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(
                    stdout: content,
                    stderr: "",
                    exitCode: 0,
                    stdoutData: Data(content.utf8)
                ),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let preview = try await inspector.fileContents(
            url: "https://svn.example.com/repos/project/trunk/README.md",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(preview.sourceIdentifier == "https://svn.example.com/repos/project/trunk/README.md")
        #expect(preview.text == content)
        #expect(!preview.isBinary)
        #expect(requests.count == 1)
        #expect(
            requests[0].arguments ==
            ["cat", "--", "https://svn.example.com/repos/project/trunk/README.md"]
        )
    }

    @Test func testWorkingCopyBaseContentsUsesBaseRevision() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "base\n", stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let preview = try await inspector.workingCopyBaseContents(
            at: "/repo/project/README.md",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(preview.text == "base\n")
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["cat", "-r", "BASE", "--", "/repo/project/README.md"])
        #expect(requests[0].workingDirectory == "/repo/project")
    }

    @Test func testExportWorkingCopyBaseUsesForceExportCommand() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        try await inspector.exportWorkingCopyBase(
            at: "/repo/project/Docs",
            to: "/tmp/export/Docs",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(requests.count == 1)
        #expect(
            requests[0].arguments ==
            ["export", "-r", "BASE", "--force", "--", "/repo/project/Docs", "/tmp/export/Docs"]
        )
        #expect(requests[0].workingDirectory == "/repo/project")
    }

    @Test func testFileContentsMarksBinaryDataAsBinary() async throws {
        let binaryData = Data([0x00, 0x01, 0x02, 0x03])
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(
                    stdout: String(decoding: binaryData, as: UTF8.self),
                    stderr: "",
                    exitCode: 0,
                    stdoutData: binaryData
                ),
            ]
        )
        let inspector = SubversionRepositoryInspector(runner: runner)

        let preview = try await inspector.fileContents(
            url: "https://svn.example.com/repos/project/trunk/logo.bin",
            context: .foreground
        )

        #expect(preview.isBinary)
        #expect(preview.text == nil)
        #expect(preview.byteCount == 4)
    }
}
