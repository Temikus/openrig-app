import Foundation

/// How many times a Claude Code seat's conversation has been compacted, from its native transcript.
///
/// OpenRig 0.7.22 doesn't count compactions (see the seat-health assessment). Claude Code writes one
/// `"subtype":"compact_boundary"` line per compaction, with `compactMetadata.trigger` `auto` or `manual`, into the
/// session's JSONL file. A new occupant is a new conversation with a new file, so the count is per occupant.
public struct CompactionTally: Sendable, Equatable {
    public var auto = 0
    public var manual = 0
    /// The first entry's time: when this occupant's conversation started.
    public var since: Date?

    public init(auto: Int = 0, manual: Int = 0, since: Date? = nil) {
        self.auto = auto
        self.manual = manual
        self.since = since
    }

    public var total: Int { auto + manual }
}

/// How the count reads against the person's thresholds.
public enum CompactionLevel: Sendable, Equatable, Comparable {
    case fine, warn, high

    /// Orange at `warn` and above, red at `high` and above (the person's defaults: 4 and 6).
    public static func of(_ count: Int, warn: Int = 4, high: Int = 6) -> CompactionLevel {
        if count >= max(high, warn) { return .high }
        if count >= warn { return .warn }
        return .fine
    }
}

public enum ClaudeTranscript {
    /// `<home>/projects/<cwd, every character but letters and digits as ->/<session>.jsonl`: where Claude Code keeps
    /// a session started in `cwd`. `home` is the seat's runtime home (`CLAUDE_CONFIG_DIR`, else `~/.claude`) and
    /// `session` the graph's `resumeToken`.
    public static func path(home: String, cwd: String, session: String) -> URL? {
        guard !session.isEmpty, session.allSatisfy({ $0.isHexDigit || $0 == "-" }), !home.isEmpty, !cwd.isEmpty
        else { return nil }
        return URL(filePath: home).appending(path: "projects").appending(path: slug(cwd))
            .appending(path: "\(session).jsonl")
    }

    static func slug(_ cwd: String) -> String {
        String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }
}

/// A transcript read so far: where to start the next read, the partial line it ended on, and the tally.
public struct CompactionScan: Sendable, Equatable {
    public var offset: UInt64 = 0
    /// Bytes after the last newline, kept until the line ends: Claude Code may be mid-write.
    public var carry = Data()
    public var tally = CompactionTally()

    public init() {}

    /// Takes the bytes from `offset` on and counts each complete line's compactions.
    public mutating func read(_ bytes: Data) {
        offset += UInt64(bytes.count)
        var buffer = carry
        buffer.append(bytes)
        guard let last = buffer.lastIndex(of: 0x0A) else {
            carry = buffer
            return
        }
        let complete = buffer[buffer.startIndex..<last]
        carry = Data(buffer[buffer.index(after: last)...])
        for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) { count(Data(line)) }
    }

    /// Only lines that name a boundary are decoded; the rest (most of an 18 MB file) are skipped by a byte search.
    private static let marker = Data("\"compact_boundary\"".utf8)
    private static let timestamp = Data("\"timestamp\"".utf8)

    private mutating func count(_ line: Data) {
        if tally.since == nil, line.range(of: Self.timestamp) != nil {
            struct Stamped: Decodable { var timestamp: String? }
            if let stamp = (try? JSONDecoder().decode(Stamped.self, from: line))?.timestamp {
                tally.since = Self.date(stamp)
            }
        }
        guard line.range(of: Self.marker) != nil else { return }
        struct Entry: Decodable {
            struct Meta: Decodable { var trigger: String? }
            var subtype: String?
            var compactMetadata: Meta?
        }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: line), entry.subtype == "compact_boundary"
        else { return }
        if entry.compactMetadata?.trigger == "manual" { tally.manual += 1 } else { tally.auto += 1 }
    }

    static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

/// Reads each seat's transcript incrementally, off the main thread: only the bytes added since the last read.
public actor CompactionReader {
    private var scans: [URL: CompactionScan] = [:]

    public init() {}

    /// The tally for the transcript at `file`, nil when it doesn't exist. A file shorter than what was read (replaced
    /// or rewritten) is read again from the start.
    public func tally(at file: URL) -> CompactionTally? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? UInt64 else {
            scans[file] = nil
            return nil
        }
        var scan = scans[file] ?? CompactionScan()
        if size < scan.offset { scan = CompactionScan() }
        if size > scan.offset, let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            try? handle.seek(toOffset: scan.offset)
            // In pieces, so a first read of a long transcript doesn't hold it all in memory.
            while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty { scan.read(chunk) }
        }
        scans[file] = scan
        return scan.tally
    }

    /// Forget transcripts no seat names any more (a handover's predecessor, a deleted rig).
    public func keep(only files: Set<URL>) {
        scans = scans.filter { files.contains($0.key) }
    }
}

/// The compaction mark's colours, as sRGB, so their contrast is checked in a test. They are fixed rather than
/// appearance-adaptive, so the same ratio holds in light and dark mode.
public enum CompactionColors {
    public struct RGB: Sendable, Equatable {
        public var red, green, blue: Double

        public init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        public init(hex: UInt32) {
            self.init(Double(hex >> 16 & 0xFF) / 255, Double(hex >> 8 & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }

        /// WCAG relative luminance.
        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    /// System orange, with black text: about 9.6:1. (White on it is 2.2:1.)
    public static let warnFill = RGB(hex: 0xFF9500)
    public static let warnText = RGB(0, 0, 0)
    /// A deeper red than system red, so white caption text reads: about 5.6:1. (White on system red is about 3.5:1.)
    public static let highFill = RGB(hex: 0xC62828)
    public static let highText = RGB(1, 1, 1)

    public static func fill(_ level: CompactionLevel) -> RGB? {
        switch level {
        case .fine: nil
        case .warn: warnFill
        case .high: highFill
        }
    }

    public static func text(_ level: CompactionLevel) -> RGB? {
        switch level {
        case .fine: nil
        case .warn: warnText
        case .high: highText
        }
    }

    /// WCAG contrast ratio, 1 to 21.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (a.luminance, b.luminance)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
