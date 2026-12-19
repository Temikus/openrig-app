import Foundation
import Testing

@testable import RigDomain

/// Seat health slice 1: a Claude Code seat's compactions, from its transcript.
@Suite struct CompactionsTests {
    /// Shaped like Claude Code's JSONL (2026-11-29): a user turn, a boundary of each kind, an assistant turn.
    static let start = #"{"type":"user","timestamp":"2026-11-24T04:06:50.123Z","message":{"content":"hi"}}"#
    static let auto =
        #"{"type":"system","subtype":"compact_boundary","timestamp":"2026-11-25T02:55:43.930Z","compactMetadata":{"trigger":"auto","preTokens":430662}}"#
    static let manual =
        #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"manual","preTokens":120000}}"#
    /// A message that only mentions the word, as this very slice's transcript does.
    static let mention = #"{"type":"assistant","message":{"content":"grep \"compact_boundary\" in the file"}}"#

    func lines(_ lines: String...) -> Data { Data((lines.joined(separator: "\n") + "\n").utf8) }

    @Test func countsAutoAndManualAndTheStart() {
        var scan = CompactionScan()
        scan.read(lines(Self.start, Self.auto, Self.mention, Self.manual, Self.auto))
        #expect(scan.tally.auto == 2)
        #expect(scan.tally.manual == 1)
        #expect(scan.tally.total == 3)
        #expect(scan.tally.since == CompactionScan.date("2026-11-24T04:06:50.123Z"))
    }

    @Test func aPartialLastLineWaitsForItsEnd() {
        var scan = CompactionScan()
        let line = Data((Self.auto + "\n").utf8)
        let cut = line.count / 2
        scan.read(Data(line[..<cut]))
        #expect(scan.tally.total == 0, "half a line isn't counted")
        #expect(scan.offset == UInt64(cut))
        scan.read(Data(line[cut...]))
        #expect(scan.tally.auto == 1)
        #expect(scan.carry.isEmpty)
    }

    /// A throwaway Claude Code home with transcripts in its project folders.
    final class Home {
        static let token = "cddcfa24-bdad-4af9-b15c-3927fa65c8d5"
        let url = FileManager.default.temporaryDirectory.appending(path: "compactions-\(UUID().uuidString)")
        var path: String { url.path(percentEncoded: false) }

        deinit { try? FileManager.default.removeItem(at: url) }

        func file(_ cwd: String) -> URL { ClaudeTranscript.path(home: path, cwd: cwd, session: Self.token)! }

        @discardableResult func write(_ data: Data, cwd: String, modified: Date = .now) throws -> URL {
            let file = file(cwd)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
            return file
        }

        func append(_ data: Data, to file: URL) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        }

        func tally(_ reader: CompactionReader, cwd: String = "/repo") async -> CompactionTally? {
            await reader.tally(home: path, cwd: cwd, session: Self.token)
        }
    }

    @Test func readsOnlyWhatWasAdded() async throws {
        let home = Home()
        let file = try home.write(lines(Self.start, Self.auto), cwd: "/repo")
        let reader = CompactionReader()
        #expect(await home.tally(reader)?.total == 1)
        try home.append(lines(Self.manual), to: file)
        let second = try #require(await home.tally(reader))
        #expect(second.auto == 1 && second.manual == 1, "the first boundary isn't counted twice")
        #expect(await home.tally(reader) == second, "nothing new: the same tally")
    }

    @Test func aMissingFileHasNoTally() async throws {
        let home = Home()
        #expect(await home.tally(CompactionReader()) == nil, "no projects folder")
        try FileManager.default.createDirectory(
            at: home.url.appending(path: "projects/-other"), withIntermediateDirectories: true)
        #expect(await home.tally(CompactionReader()) == nil)
    }

    /// A file rewritten shorter than what was read starts again; a new occupant's file is a new path anyway.
    @Test func aReplacedFileIsReadAgain() async throws {
        let home = Home()
        try home.write(lines(Self.start, Self.auto, Self.auto, Self.auto), cwd: "/repo")
        let reader = CompactionReader()
        #expect(await home.tally(reader)?.total == 3)
        try home.write(lines(Self.start), cwd: "/repo")
        #expect(await home.tally(reader)?.total == 0)
    }

    /// Same size or larger, a different file can't be read on from the old offset.
    @Test func aFileReplacedByALongerOneIsReadAgain() async throws {
        let home = Home()
        let file = try home.write(lines(Self.start, Self.auto, Self.auto), cwd: "/repo")
        let reader = CompactionReader()
        #expect(await home.tally(reader)?.total == 2)
        try lines(Self.start, Self.manual, Self.mention, Self.mention, Self.mention).write(to: file, options: .atomic)
        let replaced = try #require(await home.tally(reader))
        #expect(replaced.auto == 0 && replaced.manual == 1)
    }

    /// Searching every project folder is the costly part, so a miss isn't searched again at once. The launch folder
    /// is still checked each time.
    @Test func aMissWaitsBeforeTheProjectFoldersAreSearchedAgain() async throws {
        let home = Home()
        let reader = CompactionReader(searchAgainAfter: 3600)
        #expect(await home.tally(reader) == nil)
        try home.write(lines(Self.start, Self.auto), cwd: "/repo/.claude/worktrees/x")
        #expect(await home.tally(reader) == nil, "not searched again yet")
        #expect(await home.tally(CompactionReader(searchAgainAfter: 0))?.total == 1)
        try home.write(lines(Self.start, Self.auto, Self.auto), cwd: "/repo")
        #expect(await home.tally(reader)?.total == 2, "the launch folder is always checked")
    }

    /// Claude Code's EnterWorktree moves the transcript to the worktree's project folder, and ExitWorktree back.
    @Test func aTranscriptIsFollowedIntoAWorktreeAndBack() async throws {
        let home = Home()
        let launch = try home.write(lines(Self.start, Self.auto), cwd: "/repo")
        let reader = CompactionReader()
        #expect(await home.tally(reader)?.total == 1)

        let worktree = home.file("/repo/.claude/worktrees/x")
        try FileManager.default.createDirectory(
            at: worktree.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: launch, to: worktree)
        try home.append(lines(Self.manual), to: worktree)
        let moved = try #require(await home.tally(reader))
        #expect(moved.auto == 1 && moved.manual == 1, "carries on from where it was, without counting twice")
        #expect(await home.tally(CompactionReader()) == moved, "found without having seen the launch folder")

        try FileManager.default.moveItem(at: worktree, to: launch)
        try home.append(lines(Self.auto), to: launch)
        #expect(await home.tally(reader)?.total == 3)
    }

    @Test func theLaunchFolderWinsThenTheNewestFile() throws {
        let home = Home()
        let find = { ClaudeTranscript.find(home: home.path, cwd: "/repo", session: Home.token)?.standardizedFileURL }
        try home.write(lines(Self.start), cwd: "/old", modified: .now - 3600)
        let newer = try home.write(lines(Self.start), cwd: "/new", modified: .now - 60)
        #expect(find() == newer.standardizedFileURL)
        let launch = try home.write(lines(Self.start), cwd: "/repo", modified: .now - 7200)
        #expect(find() == launch.standardizedFileURL)
        #expect(ClaudeTranscript.find(home: home.path, cwd: "/repo", session: "../old/x") == nil, "a token, not a path")
    }

    @Test func aForgottenTranscriptIsReadAfresh() async throws {
        let home = Home()
        try home.write(lines(Self.start, Self.auto), cwd: "/repo")
        let reader = CompactionReader()
        _ = await home.tally(reader)
        await reader.keep(only: [Home.token])
        #expect(await reader.held == 1)
        await reader.keep(only: [])
        #expect(await reader.held == 0)
        #expect(await home.tally(reader)?.total == 1)
    }

    @Test func anUnknownCountSaysWhy() {
        #expect(CompactionCount.known(CompactionTally(auto: 2)).tally?.total == 2)
        for reason in CompactionCount.Reason.allCases {
            #expect(CompactionCount.unknown(reason).tally == nil)
            #expect(!reason.words.isEmpty)
        }
    }

    @Test func theTranscriptPathFollowsClaudeCodesLayout() {
        let url = ClaudeTranscript.path(
            home: "/Users/x/.claude", cwd: "/Users/x.y/code/openrig-app",
            session: "cddcfa24-bdad-4af9-b15c-3927fa65c8d5")
        #expect(
            url?.path(percentEncoded: false)
                == "/Users/x/.claude/projects/-Users-x-y-code-openrig-app/cddcfa24-bdad-4af9-b15c-3927fa65c8d5.jsonl")
        #expect(ClaudeTranscript.path(home: "/h", cwd: "/c", session: "") == nil)
        #expect(ClaudeTranscript.path(home: "/h", cwd: "/c", session: "../../etc/passwd") == nil, "a token, not a path")
    }

    @Test func thresholdsMakeALevel() {
        #expect(CompactionLevel.of(3) == .fine)
        #expect(CompactionLevel.of(4) == .warn)
        #expect(CompactionLevel.of(5) == .warn)
        #expect(CompactionLevel.of(6) == .high)
        #expect(CompactionLevel.of(2, warn: 2, high: 3) == .warn)
        #expect(CompactionLevel.of(5, warn: 6, high: 4) == .fine, "red never comes before orange")
        #expect(CompactionLevel.of(6, warn: 6, high: 4) == .high)
    }

    /// The boundary lines' own times, in order; a line without one counts in the total only.
    @Test func eachCompactionKeepsItsTime() {
        var scan = CompactionScan()
        scan.read(lines(Self.start, Self.auto, Self.manual, Self.auto2))
        #expect(scan.tally.total == 3)
        #expect(scan.tally.times == [CompactionScan.date("2026-11-25T02:55:43.930Z")!, Self.auto2Time])
    }

    static let auto2Time = CompactionScan.date("2026-11-25T23:40:00.000Z")!
    static let auto2 =
        #"{"type":"system","subtype":"compact_boundary","timestamp":"2026-11-25T23:40:00.000Z","compactMetadata":{"trigger":"auto"}}"#

    /// Compactions at these hours before `now`.
    func tally(hoursAgo: [Double], now: Date) -> CompactionTally {
        CompactionTally(auto: hoursAgo.count, times: hoursAgo.sorted(by: >).map { now - $0 * 3600 })
    }

    @Test(arguments: [
        // Late evening, just after midnight, and midday: the window is the last 24 hours, not a calendar day.
        "2026-11-25T22:30:00Z", "2026-11-26T00:20:00Z", "2026-11-26T12:00:00Z",
    ])
    func theLastDayCountsTheLast24Hours(nowText: String) throws {
        let now = try #require(CompactionScan.date(nowText) ?? ISO8601DateFormatter().date(from: nowText))
        let tally = tally(hoursAgo: [0.1, 1, 23.9, 24, 30, 100], now: now)
        #expect(tally.count(within: 86_400, now: now) == 3, "exactly 24 hours old no longer counts")
        let rule = CompactionRule(window: .day, thresholds: CompactionThresholds(warn: 3, high: 5))
        #expect(rule.count(tally, now: now) == 3)
        #expect(rule.level(tally, now: now) == .warn)
        #expect(rule.level(tally, now: now + 3600) == .fine, "drops as the window moves on")
        let total = CompactionRule(window: .total, thresholds: CompactionThresholds(warn: 3, high: 5))
        #expect(total.count(tally, now: now) == 6)
        #expect(total.level(tally, now: now + 30 * 86_400) == .high, "the total doesn't fade")
    }

    /// A conversation younger than the window counts what it has: two in its first hour are two, not 48 a day.
    @Test func aYoungConversationIsNotExtrapolated() {
        let now = Date.now
        let tally = tally(hoursAgo: [0.2, 0.9], now: now)
        #expect(
            CompactionRule(window: .day, thresholds: CompactionThresholds(warn: 4, high: 6)).count(tally, now: now) == 2
        )
    }

    @Test func eachWindowKeepsItsOwnDefaults() {
        #expect(CompactionRule().window == .total)
        #expect(CompactionRule().thresholds == CompactionThresholds(warn: 4, high: 6))
        #expect(CompactionWindow(rawValue: "day") == .day)
    }

    /// Orange stays below red, whatever was saved or passed at launch.
    @Test(arguments: [
        (4, 6, 4, 6), (1, 2, 1, 2), (49, 50, 49, 50), (8, 1, 8, 9), (6, 6, 6, 7), (50, 50, 49, 50), (0, 0, 1, 2),
        (-3, 99, 1, 50), (99, 1, 49, 50),
    ])
    func crossedThresholdsAreRepaired(warn: Int, high: Int, fixedWarn: Int, fixedHigh: Int) {
        let fixed = CompactionThresholds(warn: warn, high: high)
        #expect(fixed.warn == fixedWarn && fixed.high == fixedHigh)
        #expect(fixed.warnRange.contains(fixed.warn) && fixed.highRange.contains(fixed.high))
    }

    /// Caption text needs 4.5:1, and 7:1 with Increase Contrast. White on system orange was 2.2:1.
    @Test(arguments: [CompactionLevel.warn, .high], CompactionColors.Appearance.allCases)
    func theMarksTextReadsOnItsFill(level: CompactionLevel, appearance: CompactionColors.Appearance) throws {
        let paint = try #require(CompactionColors.paint(level, appearance))
        let needed = appearance.highContrast ? 7.0 : 4.5
        #expect(CompactionColors.contrast(paint.text, paint.fill) >= needed)
    }

    /// The canvas card as drawn in dark mode, its lightest case. Red alone was 2.3:1 on it.
    @Test func theMarkStandsOutFromADarkCard() throws {
        let card = CompactionColors.RGB(hex: 0x323232)
        for appearance in [CompactionColors.Appearance.dark, .darkHighContrast] {
            for level in [CompactionLevel.warn, .high] {
                let paint = try #require(CompactionColors.paint(level, appearance))
                #expect(CompactionColors.contrast(paint.edge, card) >= 3, "\(level) \(appearance)")
            }
        }
    }

    @Test func noMarkBelowOrangeAndKnownRatios() {
        for appearance in CompactionColors.Appearance.allCases {
            #expect(CompactionColors.paint(.fine, appearance) == nil)
        }
        let (white, black) = (CompactionColors.RGB(1, 1, 1), CompactionColors.RGB(0, 0, 0))
        #expect(CompactionColors.contrast(white, black) == 21)
        #expect(CompactionColors.contrast(white, CompactionColors.RGB(hex: 0xFF3B30)) < 4.5, "system red")
    }
}
