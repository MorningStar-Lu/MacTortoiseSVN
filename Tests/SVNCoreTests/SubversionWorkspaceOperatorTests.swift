@testable import SVNCore
import Testing

struct SubversionWorkspaceOperatorTests {
    @Test func testUpdateReportsTLSErrorWithOnlyServerAndPort() async throws {
        let stderr = """
        svn: E170013: Unable to connect to a repository at URL 'https://user@example.test:9000/svn/project'
        svn: E120171: Error running context: An error occurred during SSL communication
        """
        let runner = RecordingSubversionRunner(results: [
            SubversionCLIInvocationResult(stdout: "", stderr: stderr, exitCode: 1),
        ])
        do {
            _ = try await SubversionWorkspaceOperator(runner: runner).update(rootPath: "/repo", context: .foreground)
            Issue.record("The failed update was reported as successful")
        } catch {
            let failure = try #require(SVNConnectionFailure(error: error))
            #expect(failure.reason == .tls)
            #expect(failure.endpoint == "example.test:9000")
        }
    }

    @Test func testTLSFailureChecksStderrAndAllowsMissingURL() throws {
        let connectionError = SubversionRepositoryInspectorError.commandFailed(
            arguments: ["log"], exitCode: 1, stderr: "svn: E170013: Unable to connect to a repository"
        )
        #expect(SVNConnectionFailure(error: connectionError) == nil)
        let bridgeError = RustBridgeError.commandFailed(
            executablePath: "mtsvn-rs", arguments: ["bridge-commit"], exitCode: 1,
            stderr: "svn: E120171: Error running context: An error occurred during SSL communication"
        )
        let failure = try #require(SVNConnectionFailure(error: bridgeError))
        #expect(failure.endpoint == nil)
    }

    @Test func testCertificateAndAuthenticationFailuresHaveDistinctCauses() throws {
        let server = "svn: E170013: Unable to connect to a repository at URL 'https://someone@example.test/project'\n"
        let certificate = try #require(SVNConnectionFailure(stderr: server + "svn: E230001: SSL certificate verification failed"))
        #expect(certificate.reason == .certificate)
        #expect(certificate.endpoint == "example.test")
        let authentication = try #require(SVNConnectionFailure(stderr: server + "svn: E215004: No more credentials"))
        #expect(authentication.reason == .authentication)
        #expect(authentication.endpoint == "example.test")
    }

    @Test func testUpdateParsesChangedPathsRevisionAndConflictFlag() async throws {
        let output = """
        Updating '/repo':
        U    /repo/README.md
        C    /repo/Docs/Guide.md
        Updated to revision 42.
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: output, stderr: "", exitCode: 0),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let result = try await workspaceOperator.update(
            rootPath: "/repo",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(result.rootPath == "/repo")
        #expect(result.updatedPaths == ["/repo/README.md", "/repo/Docs/Guide.md"])
        #expect(result.resultingRevision == 42)
        #expect(result.hasConflicts)
        #expect(requests.count == 1)
        #expect(
            requests[0].arguments ==
            ["update", "--depth", "infinity", "--accept", "postpone", "--", "/repo"]
        )
    }

    @Test func testRevertParsesRevertedPaths() async throws {
        let output = """
        Reverted '/repo/README.md'
        Reverted '/repo/Docs/Guide.md'
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: output, stderr: "", exitCode: 0),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let result = try await workspaceOperator.revert(
            paths: ["/repo/Docs/Guide.md", "/repo/README.md"],
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(result.requestedPaths == ["/repo/Docs/Guide.md", "/repo/README.md"])
        #expect(result.revertedPaths == ["/repo/README.md", "/repo/Docs/Guide.md"])
        #expect(!result.removeAdded)
        #expect(requests.count == 1)
        #expect(
            requests[0].arguments ==
            ["revert", "--depth", "infinity", "--", "/repo/Docs/Guide.md", "/repo/README.md"]
        )
    }

    @Test func testCleanupUsesCleanupCommand() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let result = try await workspaceOperator.cleanup(
            rootPath: "/repo",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(result.rootPath == "/repo")
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["cleanup", "--", "/repo"])
    }

    @Test func testResolveParsesResolvedPathsAndAcceptStrategy() async throws {
        let output = """
        Merge conflicts in '/repo/README.md' marked as resolved.
        Tree conflicts in '/repo/Docs' marked as resolved.
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: output, stderr: "", exitCode: 0),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let result = try await workspaceOperator.resolve(
            paths: ["/repo/Docs", "/repo/README.md"],
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(result.requestedPaths == ["/repo/Docs", "/repo/README.md"])
        #expect(result.resolvedPaths == ["/repo/README.md", "/repo/Docs"])
        #expect(result.acceptStrategy == "working")
        #expect(requests.count == 1)
        #expect(
            requests[0].arguments ==
            ["resolve", "--accept", "working", "--depth", "infinity", "--", "/repo/Docs", "/repo/README.md"]
        )
    }

    @Test func testCheckoutUsesCheckoutCommandAndParsesRevision() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(
                    stdout: "Checked out revision 12.\n",
                    stderr: "",
                    exitCode: 0
                ),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let result = try await workspaceOperator.checkout(
            repositoryURL: "https://svn.example.com/project/trunk",
            destinationPath: "/work/project",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(result.revision == 12)
        #expect(
            requests[0].arguments ==
            ["checkout", "--depth", "infinity", "--", "https://svn.example.com/project/trunk", "/work/project"]
        )
    }

    @Test func testImportUsesImportCommandAndParsesCommittedRevision() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(
                    stdout: "Adding         /work/import/README.md\nCommitted revision 13.\n",
                    stderr: "",
                    exitCode: 0
                ),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let result = try await workspaceOperator.importPath(
            sourcePath: "/work/import",
            repositoryURL: "https://svn.example.com/project/trunk",
            message: "Initial import",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(result.revision == 13)
        #expect(
            requests[0].arguments ==
            ["import", "-m", "Initial import", "--", "/work/import", "https://svn.example.com/project/trunk"]
        )
    }

    @Test func testExportUsesExportCommand() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        _ = try await workspaceOperator.export(
            source: "/work/project",
            destinationPath: "/tmp/project-export",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(
            requests[0].arguments ==
            ["export", "--force", "--", "/work/project", "/tmp/project-export"]
        )
    }

    @Test func testSwitchAndRelocateUseExpectedCommands() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "At revision 21.\n", stderr: "", exitCode: 0),
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let workspaceOperator = SubversionWorkspaceOperator(runner: runner)

        let switchResult = try await workspaceOperator.switchWorkingCopy(
            workingCopyPath: "/work/project",
            repositoryURL: "https://svn.example.com/project/branches/release",
            context: .foreground
        )
        _ = try await workspaceOperator.relocate(
            workingCopyPath: "/work/project",
            fromURL: "https://old.example.com/svn",
            toURL: "https://new.example.com/svn",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(switchResult.revision == 21)
        #expect(
            requests[0].arguments ==
            ["switch", "--depth", "infinity", "--", "https://svn.example.com/project/branches/release", "/work/project"]
        )
        #expect(
            requests[1].arguments ==
            ["relocate", "--", "https://old.example.com/svn", "https://new.example.com/svn", "/work/project"]
        )
    }
}
