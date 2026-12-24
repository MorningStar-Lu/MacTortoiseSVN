@testable import SVNCore
import Testing

struct SubversionDiffInspectorTests {
    @Test func testWorkingCopyDiffReturnsRawDiffTextUsingProvidedWorkingCopyRoot() async throws {
        let diff = """
        Index: README.md
        ===================================================================
        --- README.md    (revision 12)
        +++ README.md    (working copy)
        @@ -1 +1 @@
        -old
        +new
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: diff, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionDiffInspector(runner: runner)

        let preview = try await inspector.workingCopyDiff(
            at: "/repo/project/README.md",
            workingCopyRoot: "/repo/project",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(preview.targetPath == "/repo/project/README.md")
        #expect(preview.rawText == diff)
        #expect(!preview.isEmpty)
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["diff", "--", "/repo/project/README.md"])
        #expect(requests[0].workingDirectory == "/repo/project")
    }

    @Test func testWorkingCopyDiffFallsBackToParentDirectoryWhenRootIsNotProvided() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: "", stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionDiffInspector(runner: runner)

        let preview = try await inspector.workingCopyDiff(
            at: "/repo/project/Docs/Guide.md",
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(preview.isEmpty)
        #expect(requests.count == 1)
        #expect(requests[0].workingDirectory == "/repo/project/Docs")
    }

    @Test func testWorkingCopyDiffThrowsCommandFailureForSVNError() async throws {
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(
                    stdout: "",
                    stderr: "svn: E155010: The node was not found.",
                    exitCode: 1
                ),
            ]
        )
        let inspector = SubversionDiffInspector(runner: runner)

        do {
            _ = try await inspector.workingCopyDiff(
                at: "/repo/project/README.md",
                workingCopyRoot: "/repo/project",
                context: .foreground
            )
            Issue.record("Expected workingCopyDiff to throw.")
        } catch let error as SubversionDiffInspectorError {
            #expect(
                error ==
                .commandFailed(
                    arguments: ["diff", "--", "/repo/project/README.md"],
                    exitCode: 1,
                    stderr: "svn: E155010: The node was not found."
                )
            )
        }
    }

    @Test func testRevisionDiffUsesChangeRevisionInvocation() async throws {
        let diff = """
        Index: README.md
        ===================================================================
        --- README.md    (revision 12)
        +++ README.md    (revision 13)
        @@ -1 +1 @@
        -before
        +after
        """
        let runner = RecordingSubversionRunner(
            results: [
                SubversionCLIInvocationResult(stdout: diff, stderr: "", exitCode: 0),
            ]
        )
        let inspector = SubversionDiffInspector(runner: runner)

        let preview = try await inspector.revisionDiff(
            at: "/repo/project",
            revision: 13,
            context: .foreground
        )
        let requests = await runner.requests()

        #expect(preview.targetPath == "r13")
        #expect(preview.rawText == diff)
        #expect(requests.count == 1)
        #expect(requests[0].arguments == ["diff", "-c", "13", "--", "/repo/project"])
        #expect(requests[0].workingDirectory == "/repo/project")
    }
}
