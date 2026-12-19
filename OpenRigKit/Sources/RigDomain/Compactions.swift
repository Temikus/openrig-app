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
    /// When each compaction happened, oldest first. A boundary line without a time counts in the total only.
    public var times: [Date]

    public init(auto: Int = 0, manual: Int = 0, since: Date? = nil, times: [Date] = []) {
        self.auto = auto
        self.manual = manual
        self.since = since
        self.times = times
    }

    public var total: Int { auto + manual }

    /// Compactions in the 24 hours before `now`: what the mark counts in its 24-hour window.
    public func lastDay(now: Date) -> Int { count(within: 86_400, now: now) }

    /// Compactions less than `seconds` before `now`.
    public func count(within seconds: TimeInterval, now: Date) -> Int {
        times.count { now.timeIntervalSince($0) < seconds }
    }
}

/// What the mark counts: every compaction since the conversation started, or those in the last 24 hours.
public enum CompactionWindow: String, Sendable, CaseIterable, Identifiable {
    case total, day

    public var id: Self { self }
}

/// The window the person picked and its pair of thresholds.
public struct CompactionRule: Sendable, Equatable {
    public var window: CompactionWindow
    public var thresholds: CompactionThresholds

    public init(window: CompactionWindow = .total, thresholds: CompactionThresholds = .init(warn: 4, high: 6)) {
        self.window = window
        self.thresholds = thresholds
    }

    public func count(_ tally: CompactionTally, now: Date) -> Int {
        switch window {
        case .total: tally.total
        case .day: tally.lastDay(now: now)
        }
    }

    public func level(_ tally: CompactionTally, now: Date) -> CompactionLevel {
        .of(count(tally, now: now), warn: thresholds.warn, high: thresholds.high)
    }
}

/// A seat's compactions, or why the app can't count them.
public enum CompactionCount: Sendable, Equatable {
    case known(CompactionTally)
    case unknown(Reason)

    public enum Reason: Sendable, Equatable, CaseIterable {
        case notClaudeCode, daemonElsewhere, statusUnread, noTranscript

        /// For the inspector, in place of the count.
        public var words: String {
            switch self {
            case .notClaudeCode: "Counted for Claude Code seats only"
            case .daemonElsewhere: "Not known: the daemon is on another Mac"
            case .statusUnread: "Not known: couldn't read the seat's status"
            case .noTranscript: "Not known: transcript not found"
            }
        }
    }

    public var tally: CompactionTally? {
        if case .known(let tally) = self { tally } else { nil }
    }
}

/// The person's two thresholds, with orange always below red. Crossed values are repaired: red moves above orange.
public struct CompactionThresholds: Sendable, Equatable {
    public static let range = 1...50
    public let warn: Int
    public let high: Int

    public init(warn: Int, high: Int) {
        let (low, top) = (Self.range.lowerBound, Self.range.upperBound)
        self.warn = min(max(warn, low), top - 1)
        self.high = min(max(high, self.warn + 1), top)
    }

    /// What each can be set to while the other stays.
    public var warnRange: ClosedRange<Int> { Self.range.lowerBound...(high - 1) }
    public var highRange: ClosedRange<Int> { (warn + 1)...Self.range.upperBound }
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

    /// The session's transcript: in the launch folder's project, else in any other, the newest first. Claude Code's
    /// EnterWorktree moves the file to the worktree's project folder while `cwd` stays the launch folder.
    /// `searchProjects: false` checks the launch folder only.
    static func find(home: String, cwd: String, session: String, searchProjects: Bool = true) -> URL? {
        guard let launch = path(home: home, cwd: cwd, session: session) else { return nil }
        let files = FileManager.default
        if files.fileExists(atPath: launch.path) { return launch }
        guard searchProjects else { return nil }
        let projects = launch.deletingLastPathComponent().deletingLastPathComponent()
        let folders = (try? files.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> (url: URL, modified: Date)? in
            let file = folder.appending(path: launch.lastPathComponent)
            guard let attributes = try? files.attributesOfItem(atPath: file.path) else { return nil }
            return (file, attributes[.modificationDate] as? Date ?? .distantPast)
        }
        .max { $0.modified < $1.modified }?.url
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
            var timestamp: String?
            var compactMetadata: Meta?
        }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: line), entry.subtype == "compact_boundary"
        else { return }
        if entry.compactMetadata?.trigger == "manual" { tally.manual += 1 } else { tally.auto += 1 }
        if let time = entry.timestamp.flatMap(Self.date) { tally.times.append(time) }
    }

    static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

/// Reads each seat's transcript incrementally, off the main thread: only the bytes added since the last read.
public actor CompactionReader {
    /// By session, not by file, so a transcript that moves folder is read on from where it was. `identity` is the
    /// file's number, which a move keeps and a replacement changes.
    private var read: [String: (file: URL, identity: Int?, scan: CompactionScan)] = [:]
    /// When each session's search of every project folder last found nothing.
    private var missed: [String: Date] = [:]
    private let searchAgainAfter: TimeInterval

    public init(searchAgainAfter: TimeInterval = 30) {
        self.searchAgainAfter = searchAgainAfter
    }

    var held: Int { read.count }

    /// The tally for `session`'s transcript, nil when there is none. A replaced file, or one shorter than what was
    /// read, is read again from the start.
    public func tally(home: String, cwd: String, session: String) -> CompactionTally? {
        let known = read[session]
        // Look through the project folders only when the file isn't where it was.
        let place = known.flatMap { facts(of: $0.file) == nil ? nil : $0.file }
        let search = missed[session].map { Date.now.timeIntervalSince($0) >= searchAgainAfter } ?? true
        guard
            let file = place ?? ClaudeTranscript.find(home: home, cwd: cwd, session: session, searchProjects: search),
            let (size, identity) = facts(of: file)
        else {
            read[session] = nil
            if search { missed[session] = .now }
            return nil
        }
        missed[session] = nil
        var scan = known?.scan ?? CompactionScan()
        if size < scan.offset || identity != known?.identity { scan = CompactionScan() }
        if size > scan.offset, let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            try? handle.seek(toOffset: scan.offset)
            // In pieces, so a first read of a long transcript doesn't hold it all in memory.
            while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty { scan.read(chunk) }
        }
        read[session] = (file, identity, scan)
        return scan.tally
    }

    /// Forget sessions no seat names any more (a handover's predecessor, a deleted rig).
    public func keep(only sessions: Set<String>) {
        read = read.filter { sessions.contains($0.key) }
        missed = missed.filter { sessions.contains($0.key) }
    }

    private func facts(of file: URL) -> (size: UInt64, identity: Int?)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
            let size = attributes[.size] as? UInt64
        else { return nil }
        return (size, attributes[.systemFileNumber] as? Int)
    }
}

/// The compaction mark's colours, as sRGB, so a test checks their contrast. The app's `Theme` draws with them.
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

    public enum Appearance: Sendable, CaseIterable {
        case light, dark, lightHighContrast, darkHighContrast
        var highContrast: Bool { self == .lightHighContrast || self == .darkHighContrast }
    }

    /// `edge` is the mark's outline: the fill's own colour where the fill stands out from what is behind it.
    public struct Paint: Sendable, Equatable {
        public let text, fill, edge: RGB
    }

    /// Nil below orange, where there is no mark.
    public static func paint(_ level: CompactionLevel, _ appearance: Appearance) -> Paint? {
        let (white, black) = (RGB(1, 1, 1), RGB(0, 0, 0))
        // System orange with black text, about 9.6:1.
        let orange = RGB(hex: 0xFF9500)
        // Deeper than system red, so white caption text reads: about 5.6:1.
        let red = RGB(hex: 0xC62828)
        let deepRed = RGB(hex: 0xA81C1C)
        return switch (level, appearance) {
        case (.fine, _): nil
        case (.warn, .lightHighContrast): Paint(text: black, fill: orange, edge: RGB(hex: 0x7A4300))
        case (.warn, _): Paint(text: black, fill: orange, edge: orange)
        case (.high, .light): Paint(text: white, fill: red, edge: red)
        // The red fill is only 2.3:1 on a dark card, so a lighter edge outlines it.
        case (.high, .dark): Paint(text: white, fill: red, edge: RGB(hex: 0xF0625A))
        case (.high, .lightHighContrast): Paint(text: white, fill: deepRed, edge: deepRed)
        case (.high, .darkHighContrast): Paint(text: white, fill: deepRed, edge: RGB(hex: 0xFF9A92))
        }
    }

    /// WCAG contrast ratio, 1 to 21.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (a.luminance, b.luminance)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
