import Foundation
import Testing

@testable import RigClient

@Suite struct RigActionArgvTests {
    @Test func send() {
        let a = RigAction.send(session: "dev-b1@denkeeper", text: "please rebase; then `rm -rf` nothing")
        #expect(a.arguments == ["send", "dev-b1@denkeeper", "please rebase; then `rm -rf` nothing", "--json"])
        #expect(a.stdin == nil, "argv goes straight to exec, never through a shell")
    }

    @Test func create() {
        let a = RigAction.create(
            destination: "dev-b1@denkeeper", summary: "Fix login", body: "Details\nhere", priority: .urgent)
        #expect(
            a.arguments == [
                "queue", "create", "--destination", "dev-b1@denkeeper", "--summary", "Fix login",
                "--priority", "urgent", "--body-file", "-", "--json",
            ])
        #expect(a.stdin == "Details\nhere")
    }

    @Test func createWithoutBodyUsesTheSummary() {
        let a = RigAction.create(destination: "x@r", summary: "Do it", body: "", priority: .routine)
        #expect(a.stdin == "Do it", "the daemon requires a body")
    }

    @Test func handoff() {
        let a = RigAction.handoff(id: "qitem-1", to: "rev@r", summary: "Review it", body: nil)
        #expect(a.arguments == ["queue", "handoff", "qitem-1", "--to", "rev@r", "--summary", "Review it", "--json"])
        let withBody = RigAction.handoff(id: "qitem-1", to: "rev@r", summary: "Review it", body: "notes")
        #expect(withBody.arguments.suffix(3) == ["--body-file", "-", "--json"])
        #expect(withBody.stdin == "notes")
    }

    @Test func block() {
        // Not --summary: rig 0.7.11 refuses it on every park but a registered human seat
        // (summary_evidence_not_persistable, seen live for external: and operator-human@kernel).
        let a = RigAction.block(id: "qitem-1", on: "external:pr-decision", wakeAfter: "1h", note: "Waiting on review")
        #expect(
            a.arguments == [
                "queue", "block", "qitem-1", "--on", "external:pr-decision", "--wake-after", "1h",
                "--note", "Waiting on review", "--json",
            ])
        let bare = RigAction.block(id: "qitem-1", on: "qitem-2", wakeAfter: nil, note: nil)
        #expect(bare.arguments == ["queue", "block", "qitem-1", "--on", "qitem-2", "--json"])
    }

    @Test func close() {
        let plain = RigAction.close(id: "qitem-1", reason: .noFollowOn, target: nil, resolution: "Shipped")
        #expect(
            plain.arguments == [
                "queue", "update", "qitem-1", "--state", "done", "--closure-reason", "no-follow-on",
                "--resolution", "Shipped", "--json",
            ])
        let superseded = RigAction.close(id: "qitem-1", reason: .superseded, target: "qitem-9", resolution: nil)
        #expect(superseded.arguments.contains("--closure-target"))
        #expect(superseded.arguments.contains("qitem-9"))
    }

    @Test func closeReasonsThatNeedATarget() {
        #expect(CloseReason.superseded.needsTarget)
        #expect(CloseReason.escalation.needsTarget)
        #expect(!CloseReason.noFollowOn.needsTarget)
        #expect(!CloseReason.allCases.map(\.rawValue).contains("handed_off_to"), "handoffs go through Hand off")
    }

    @Test func noteAndDeadline() {
        #expect(
            RigAction.note(id: "q", text: "checked in").arguments == [
                "queue", "update", "q", "--note", "checked in", "--json",
            ])
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(
            RigAction.newDeadline(id: "q", at: at).arguments == [
                "queue", "update", "q", "--closure-required-at", "2027-01-15T08:00:00Z", "--json",
            ])
    }

    @Test func answerPromptIsAuditedInteraction() {
        let a = RigAction.answerPrompt(
            session: "rd@r", keys: "1", reason: "OpenRig.app: allow once npx playwright test")
        #expect(
            a.arguments == [
                "send", "rd@r", "1", "--dangerously-interact", "--reason",
                "OpenRig.app: allow once npx playwright test",
                "--json",
            ])
    }

    @Test func resolve() {
        #expect(
            RigAction.resolve(id: "q", decision: "allow once: ls").arguments == [
                "queue", "resolve", "q", "--decision", "allow once: ls", "--json",
            ])
    }

    @Test func clearAttention() {
        #expect(
            RigAction.clearAttention(session: "s@r", reason: "declined").arguments == [
                "seat", "clear-attention", "s@r", "--reason", "declined", "--json",
            ])
    }

    #if os(macOS)
        /// Recorded from rig 0.8.0, after a declined prompt on a live seat.
        @Test func clearingASeatNotInAttentionIsNothingToClear() {
            let stdout = """
                {"ok":false,"code":"not_in_attention","detail":"Session startup_status is 'ready', restoreOutcome is not attention/failed, pane identity is not mismatched/missing, and its latest hook doesn't say it waits on a person — not in attention"}
                """
            #expect(CLIResult(status: 1, stdout: stdout, stderr: "").hadNothingToClear)
        }

        /// The first is the daemon's other refusal (`dist/domain/seat-attention-reconciler.js`), naming the code in
        /// its text to show that only the `code` field counts.
        @Test(arguments: [
            #"{"ok":false,"code":"not_demonstrably_responsive","detail":"Not cleared; this isn't not_in_attention."}"#,
            #"{"error":"Seat attention reconciler not configured on this daemon."}"#,
            "not_in_attention", "",
        ])
        func aRealClearAttentionFailureIsNot(stdout: String) {
            #expect(!CLIResult(status: 1, stdout: stdout, stderr: "").hadNothingToClear)
        }

        @Test func aClearedSeatHadSomethingToClear() {
            #expect(!CLIResult(status: 0, stdout: #"{"ok":true,"code":"cleared"}"#, stderr: "").hadNothingToClear)
        }
    #endif

    @Test func rigLifecycle() {
        #expect(RigAction.rigUp(rig: "kernel").arguments == ["up", "kernel", "--existing", "--yes", "--json"])
        #expect(RigAction.rigDown(rig: "kernel").arguments == ["down", "kernel", "--snapshot", "--yes", "--json"])
        #expect(RigAction.rigDown(rig: "kernel").displayCommand == "rig down kernel --snapshot --yes --json")
        #expect(RigAction.rigDown(rig: "kernel").userCommand == "rig down kernel --snapshot")
        #expect(RigAction.rigUp(rig: "kernel").userCommand == "rig up kernel --existing")
    }

    /// A retry after the save launches the rig.yaml preflight just checked (review of 049607d). Checks stay on the
    /// staged copy; only Launch writes it over the saved spec.
    @Test func aRetryAfterTheSaveLaunchesWhatWasChecked() {
        var launch = SpecLaunch(staged: "/tmp/x/pay", library: "/h/.openrig/specs/pay")
        #expect(launch.checked == "/tmp/x/pay")
        #expect(launch.update == nil)
        #expect(
            launch.steps() == [.addSpec(folder: "/tmp/x/pay"), .launchSpec(path: "/h/.openrig/specs/pay/rig.yaml")])
        #expect(
            launch.userCommands() == [
                "rig specs add /tmp/x/pay   # a temporary copy", "rig up /h/.openrig/specs/pay/rig.yaml",
            ])
        // Saved somewhere other than `library`, so launching `library` instead of what was checked would show.
        launch.saved = "/h/.openrig/specs/pay-2"
        #expect(launch.checked == "/tmp/x/pay", "later edits are checked in the staged copy, not the library")
        #expect(launch.update?.from == "/tmp/x/pay/rig.yaml")
        #expect(launch.update?.to == "/h/.openrig/specs/pay-2/rig.yaml")
        let steps = launch.steps()
        #expect(steps == [.launchSpec(path: "/h/.openrig/specs/pay-2/rig.yaml")])
        #expect(
            launch.userCommands() == [
                "cp /tmp/x/pay/rig.yaml /h/.openrig/specs/pay-2/rig.yaml   # the checked copy",
                "rig up /h/.openrig/specs/pay-2/rig.yaml",
            ])

        // Seat notes and skills beside rig.yaml: the checked ones replace the saved spec's; one removed since goes.
        launch.copiedFolders = ["seat-notes"]
        launch.removedFolders = ["seat-skills"]
        #expect(
            launch.userCommands() == [
                "cp /tmp/x/pay/rig.yaml /h/.openrig/specs/pay-2/rig.yaml   # the checked copy",
                "rm -rf /h/.openrig/specs/pay-2/seat-notes && cp -R /tmp/x/pay/seat-notes "
                    + "/h/.openrig/specs/pay-2/seat-notes   # the checked copy",
                "rm -rf /h/.openrig/specs/pay-2/seat-skills   # gone since the save",
                "rig up /h/.openrig/specs/pay-2/rig.yaml",
            ])
        launch.saved = nil
        #expect(launch.userCommands().count == 2, "before the save, rig specs add takes the whole folder")
    }

    @Test func newRigFromASpec() {
        #expect(RigAction.addSpec(folder: "/tmp/x/pay").arguments == ["specs", "add", "/tmp/x/pay", "--json"])
        // No --cwd: the spec names the project folder, so this and a later `rig up pay` start the same seats.
        let up = RigAction.launchSpec(path: "/h/.openrig/specs/pay/rig.yaml")
        #expect(up.arguments == ["up", "/h/.openrig/specs/pay/rig.yaml", "--yes", "--json"])
        #expect(up.userCommand == "rig up /h/.openrig/specs/pay/rig.yaml")
    }

    @Test func rigArchiveAndDelete() {
        #expect(RigAction.rigArchive(rig: "kernel").arguments == ["archive", "kernel", "--json"])
        #expect(RigAction.rigArchive(rig: "kernel").displayCommand == "rig archive kernel --json")
        #expect(RigAction.rigArchive(rig: "kernel").userCommand == "rig archive kernel")
        #expect(RigAction.rigDelete(rig: "kernel").arguments == ["down", "kernel", "--delete", "--yes", "--json"])
        #expect(RigAction.rigDelete(rig: "kernel").displayCommand == "rig down kernel --delete --yes --json")
        #expect(RigAction.rigDelete(rig: "kernel").userCommand == "rig down kernel --delete")
    }

    @Test func seatRepair() {
        #expect(
            RigAction.launchSeat(rig: "kernel", logicalId: "dev.b2").arguments == [
                "launch", "kernel", "dev.b2", "--json",
            ])
        #expect(
            RigAction.freshSeat(session: "dev-b2@kernel", reason: "OpenRig.app: start fresh").arguments == [
                "seat", "launch", "dev-b2@kernel", "--fresh", "--reason", "OpenRig.app: start fresh", "--json",
            ])
    }

    @Test func startDaemonHasNoJSONFlag() {
        #expect(RigAction.startDaemon.arguments == ["daemon", "start"], "rig daemon start doesn't take --json")
    }

    @Test func displayCommandQuotesForTheUser() {
        let a = RigAction.send(session: "b1@r", text: "it's done")
        #expect(a.displayCommand == "rig send b1@r 'it'\\''s done' --json")
    }
}

@Suite struct RigCLITests {
    @Test func locatesRigOrReportsMissing() {
        let missing = RigCLI.locate(searchPaths: ["/nonexistent/rig"])
        #expect(missing == nil)
    }

    @Test func environmentStampsTheHumanSeatAndAPath() {
        let env = RigCLI.environment(base: ["HOME": "/Users/x", "PATH": "/usr/bin"], actor: "human@host")
        #expect(env["OPENRIG_SESSION_NAME"] == "human@host")
        #expect(env["PATH"]?.hasPrefix("/opt/homebrew/bin:") == true, "Node's shebang needs Homebrew on PATH")
        #expect(env["NO_COLOR"] == "1")
    }

    @Test func environmentPassesSettingsToTheCLI() {
        let env = RigCLI.environment(
            base: ["PATH": "/usr/bin", "OPENRIG_URL": "http://stale:1"], actor: "human@host",
            daemonURL: URL(string: "http://127.0.0.1:7500"), bearer: "s3cret",
            extraPath: "/Users/x/.nvm/versions/node/v22/bin")
        #expect(env["OPENRIG_URL"] == "http://127.0.0.1:7500")
        #expect(env["OPENRIG_AUTH_BEARER_TOKEN"] == "s3cret")
        #expect(env["PATH"]?.hasPrefix("/Users/x/.nvm/versions/node/v22/bin:/opt/homebrew/bin:") == true)
    }

    @Test func environmentPutsThePickedNodeThenTheShellsPath() {
        let env = RigCLI.environment(
            base: ["PATH": "/usr/bin"], actor: "human@host", extraPath: "/picked/bin",
            shellPath: ["/Users/x/.nvm/versions/node/v22/bin", "/opt/homebrew/bin"])
        #expect(
            env["PATH"]?.hasPrefix("/picked/bin:/Users/x/.nvm/versions/node/v22/bin:/opt/homebrew/bin:") == true,
            "the node the person picked wins, then the one their terminal uses")
    }

    @Test func environmentLeavesUnsetSettingsAlone() {
        let env = RigCLI.environment(base: ["PATH": "/usr/bin"], actor: "human@host")
        #expect(env["OPENRIG_URL"] == nil)
        #expect(env["OPENRIG_AUTH_BEARER_TOKEN"] == nil)
    }

    @Test func failureCarriesStderr() async throws {
        let cli = RigCLI(executable: URL(filePath: "/bin/sh"), actor: "human@host")
        // /bin/sh stands in for rig: exercises stdin, exit codes and stderr capture end to end.
        let result = try await cli.run(arguments: ["-c", "cat; echo oops >&2; exit 3"], stdin: "hello")
        #expect(result.status == 3)
        #expect(result.stdout == "hello")
        #expect(result.stderr == "oops")
        #expect(!result.succeeded)
    }
}

/// Read-only: the CLI accepts the app's identity. Writes are in LiveWriteTests (`just test-live`).
@Suite(
    .enabled("needs rig and a running daemon") {
        guard await RigCLI.find() != nil else { return false }
        return (try? await DaemonHTTP(baseURL: DaemonLocator().locate().baseURL, timeout: 2).health()) != nil
    })
struct LiveCLITests {
    @Test func whoamiAsTheHumanSeat() async throws {
        let cli = try #require(await RigCLI.find())
        let result = try await cli.run(arguments: ["queue", "whoami", "--json"])
        #expect(result.succeeded, "\(result.stderr)")
        #expect(result.stdout.contains("\"session\":\"human@host\""))
    }
}
