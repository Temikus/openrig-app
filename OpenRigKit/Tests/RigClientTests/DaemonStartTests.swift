#if os(macOS)
    import Testing

    @testable import RigClient

    /// What `rig daemon start` prints, from 0.8.0's `dist/commands/daemon.js`.
    @Suite struct DaemonStartTests {
        static let started = """
            Daemon started on port 7433 (pid 4242)
            Bearer checks, from this start's environment: off.
            """

        func read(_ status: Int32, stdout: String = started, stderr: String = "") -> DaemonStart {
            DaemonStart(CLIResult(status: status, stdout: stdout, stderr: stderr))
        }

        @Test func studioReadyIsStarted() {
            #expect(read(0, stdout: Self.started + "\nStudio ready at http://127.0.0.1:7440/") == .started)
        }

        /// 0.7 says nothing about Studio.
        @Test func aStartWithNoStudioLineIsStarted() {
            #expect(read(0, stdout: "Daemon started on port 7433 (pid 4242)") == .started)
        }

        @Test func studioNotReadyWithoutAReason() {
            let stderr =
                "Core is running, but Studio is still starting. See the daemon log for its result; Core remains available."
            #expect(
                read(1, stderr: stderr)
                    == .studioNotReady(
                        "Daemon started, but Studio is still starting.\nRun: rig daemon logs"))
        }

        @Test func studioNotReadyWithAReasonAndACommand() {
            let stderr = """
                Core is running, but Studio could not start. Studio stays off rather than run without it. To run the local Studio on this computer, unset it
                Run: rig config set studio.environment_file ""
                Core remains available.
                """
            #expect(
                read(1, stderr: stderr)
                    == .studioNotReady(
                        """
                        Daemon started, but Studio could not start. Studio stays off rather than run without it. To run the local Studio on this computer, unset it
                        Run: rig config set studio.environment_file ""
                        """))
        }

        @Test func studioNotReadyWithAReasonAndNoCommand() {
            let stderr = """
                Core is running, but Studio could not start. Studio workspace is not ready.
                Core remains available.
                """
            #expect(
                read(1, stderr: stderr)
                    == .studioNotReady("Daemon started, but Studio could not start. Studio workspace is not ready."))
        }

        @Test(arguments: ["is stopping", "readiness could not be confirmed"])
        func everyStudioStateReadsAsStarted(_ what: String) {
            let stderr =
                "Core is running, but Studio \(what). See the daemon log for its result; Core remains available."
            #expect(
                read(1, stderr: stderr)
                    == .studioNotReady("Daemon started, but Studio \(what).\nRun: rig daemon logs"))
        }

        /// A rollback notice, a kept reservation or a Node warning can come first on stderr.
        @Test func linesBeforeTheStudioLineAreLeftOut() {
            let stderr = """
                Rolled Studio back from 0.4.1 to 0.4.0, the kept release this Core ships.
                Core is running, but Studio could not start. Port 7440 is taken.
                Core remains available.
                """
            #expect(
                read(1, stderr: stderr)
                    == .studioNotReady("Daemon started, but Studio could not start. Port 7440 is taken."))
        }

        @Test func aLongReasonIsCutButItsCommandIsKept() {
            let stderr = """
                Core is running, but Studio could not start. \(String(repeating: "x", count: 5000))
                Run: rig daemon logs
                Core remains available.
                """
            guard case .studioNotReady(let message) = read(1, stderr: stderr) else {
                Issue.record("not read as started")
                return
            }
            #expect(message.count < 500)
            #expect(message.hasSuffix("…\nRun: rig daemon logs"))
        }

        /// The CLI prints the same Studio line for a daemon that died while it waited, so the health read decides.
        @Test func aDaemonGoneAfterTheStudioWaitStoppedAnswering() {
            let stderr =
                "Core is running, but Studio readiness could not be confirmed. See the daemon log for its result; Core remains available."
            let start = read(1, stderr: stderr)
            #expect(start.confirmed(daemonUp: false, studioReady: false) == .stoppedAnswering)
            #expect(start.confirmed(daemonUp: true, studioReady: false) == start)
        }

        @Test func aStudioReadyByTheHealthReadIsAPlainStart() {
            let stderr =
                "Core is running, but Studio is still starting. See the daemon log for its result; Core remains available."
            #expect(read(1, stderr: stderr).confirmed(daemonUp: true, studioReady: true) == .started)
        }

        @Test func aCleanStartWithTheDaemonGoneStoppedAnswering() {
            #expect(DaemonStart.started.confirmed(daemonUp: false, studioReady: false) == .stoppedAnswering)
        }

        @Test func theHealthReadChangesNoOtherOutcome() {
            for start in [DaemonStart.started, .failed] {
                #expect(start.confirmed(daemonUp: true, studioReady: false) == start)
                #expect(start.confirmed(daemonUp: true, studioReady: true) == start)
            }
            #expect(DaemonStart.failed.confirmed(daemonUp: false, studioReady: false) == .failed)
        }

        @Test func aFailedPreflightIsFailed() {
            let stderr = """
                ✗ port: Port 7433 is already in use
                  Fix: stop the process using it, or pass --port
                """
            #expect(read(1, stdout: "", stderr: stderr) == .failed)
        }

        @Test func aFailureWithNoOutputIsFailed() {
            #expect(read(1, stdout: "", stderr: "") == .failed)
        }
    }
#endif
