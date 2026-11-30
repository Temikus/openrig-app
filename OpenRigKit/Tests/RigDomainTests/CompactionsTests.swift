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

    @Test func readsOnlyWhatWasAdded() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "compactions-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try lines(Self.start, Self.auto).write(to: file)
        let reader = CompactionReader()
        let first = try #require(await reader.tally(at: file))
        #expect(first.total == 1)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: lines(Self.manual))
        try handle.close()
        let second = try #require(await reader.tally(at: file))
        #expect(second.auto == 1 && second.manual == 1, "the first boundary isn't counted twice")
        #expect(await reader.tally(at: file) == second, "nothing new: the same tally")
    }

    @Test func aMissingFileHasNoTally() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: "no-such-\(UUID().uuidString).jsonl")
        #expect(await CompactionReader().tally(at: missing) == nil)
    }

    /// A file rewritten shorter than what was read starts again; a new occupant's file is a new path anyway.
    @Test func aReplacedFileIsReadAgain() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "compactions-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try lines(Self.start, Self.auto, Self.auto, Self.auto).write(to: file)
        let reader = CompactionReader()
        #expect(await reader.tally(at: file)?.total == 3)
        try lines(Self.start).write(to: file)
        #expect(await reader.tally(at: file)?.total == 0)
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

    /// The mark's caption text needs 4.5:1 on its fill (review of 54f5103: white on system orange was 2.2:1).
    @Test func theMarksTextReadsOnItsFill() throws {
        for level in [CompactionLevel.warn, .high] {
            let text = try #require(CompactionColors.text(level))
            let fill = try #require(CompactionColors.fill(level))
            #expect(CompactionColors.contrast(text, fill) >= 4.5, "\(level)")
        }
        #expect(CompactionColors.fill(.fine) == nil)
        // The ratios as computed, and the pairs they replaced.
        let white = CompactionColors.RGB(1, 1, 1)
        #expect(abs(CompactionColors.contrast(CompactionColors.warnText, CompactionColors.warnFill) - 9.6) < 0.1)
        #expect(abs(CompactionColors.contrast(white, CompactionColors.highFill) - 5.6) < 0.1)
        #expect(CompactionColors.contrast(white, CompactionColors.warnFill) < 4.5)
        #expect(CompactionColors.contrast(white, CompactionColors.RGB(hex: 0xFF3B30)) < 4.5, "system red")
        #expect(CompactionColors.contrast(white, CompactionColors.RGB(0, 0, 0)) == 21)
    }
}
