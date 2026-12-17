#if os(macOS)
import Foundation

/// "big pdfs from last month from github.com": what it understood, shown back to you, and the search it makes.
public struct FileQuery: Equatable, Sendable {
    public var groups: [FileGroup] = []
    public var after: Date?
    public var before: Date?
    public var minBytes: Int64?
    public var maxBytes: Int64?
    public var source: String?
    public var screenshots = false
    public var words: [String] = []
    /// One plain phrase per part, in the order they were read.
    public var understood: [String] = []

    public var isEmpty: Bool { groups.isEmpty && after == nil && before == nil && minBytes == nil && maxBytes == nil && source == nil && !screenshots && words.isEmpty }

    static let kinds: [String: FileGroup] = {
        let lists: [FileGroup: String] = [
            .pictures: "picture pictures photo photos image images", .videos: "video videos movie movies recording recordings clip clips", .audio: "audio music song songs sound",
            .pdfs: "pdf pdfs", .documents: "document documents doc docs word letter", .spreadsheets: "spreadsheet spreadsheets excel csv numbers",
            .presentations: "presentation presentations slides powerpoint keynote deck", .archives: "zip zips archive archives", .installers: "installer installers dmg dmgs", .code: "code script scripts",
        ]
        return Dictionary(uniqueKeysWithValues: lists.flatMap { g, s in s.split(separator: " ").map { (String($0), g) } })
    }()
    static let filler: Set<String> = ["a", "an", "the", "my", "i", "of", "in", "on", "with", "that", "was", "were", "is", "are", "find", "show", "me", "all", "file", "files",
                                      "called", "named", "about", "and", "or", "some", "from", "downloaded", "saved", "sent", "to", "it", "which", "size"]

    /// Simple, fixed rules: no guessing. Words it doesn't know are searched for in names and text.
    public static func parse(_ text: String, now: Date = Date(), calendar cal: Calendar = .current) -> FileQuery {
        var q = FileQuery()
        var t = " " + text.lowercased().replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "?", with: " ") + " "
        func day(_ d: Date) -> String { d.formatted(.dateTime.day().month(.wide).year()) }

        /// Takes the first match out of the text and hands back its groups.
        func take(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "(?<=\\s)" + pattern + "(?=\\s)"),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let whole = Range(m.range, in: t) else { return nil }
            let g = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: t).map { String(t[$0]) } ?? "" }
            t.replaceSubrange(whole, with: " ")
            return g
        }
        func range(_ from: Date?, _ to: Date?, _ phrase: String) {
            q.after = from
            q.before = to
            q.understood.append(phrase)
        }
        func span(_ unit: Calendar.Component, _ offset: Int) -> DateInterval? { cal.date(byAdding: unit, value: offset, to: now).flatMap { cal.dateInterval(of: unit, for: $0) } }

        // Sizes
        func bytes(_ n: String, _ u: String) -> Int64? { Double(n).map { Int64($0 * (u.hasPrefix("g") ? 1e9 : u.hasPrefix("k") ? 1e3 : 1e6)) } }
        if let g = take(#"(?:over|above|bigger than|larger than|more than|at least)\s+(\d+(?:\.\d+)?)\s*(kb|mb|gb|k|m|g)"#), let b = bytes(g[1], g[2]) {
            q.minBytes = b; q.understood.append("bigger than \(ByteFormat.string(b))")
        }
        if let g = take(#"(?:under|below|smaller than|less than|at most)\s+(\d+(?:\.\d+)?)\s*(kb|mb|gb|k|m|g)"#), let b = bytes(g[1], g[2]) {
            q.maxBytes = b; q.understood.append("smaller than \(ByteFormat.string(b))")
        }
        if q.minBytes == nil, take("(?:big|large|huge)") != nil { q.minBytes = 100_000_000; q.understood.append("big: over 100 MB") }

        // Dates
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        let monthPattern = months.map { $0 == "may" ? "may" : "\($0)|\($0.prefix(3))" }.joined(separator: "|")
        if take("today") != nil { range(cal.startOfDay(for: now), nil, "from today") }
        else if take("yesterday") != nil, let s = span(.day, -1) { range(s.start, s.end, "from yesterday, \(day(s.start))") }
        else if let g = take(#"(?:from |in )?(this|last)\s+(week|month|year)"#) {
            let unit: Calendar.Component = g[2] == "week" ? .weekOfYear : g[2] == "month" ? .month : .year
            if let s = span(unit, g[1] == "last" ? -1 : 0) { range(s.start, g[1] == "last" ? s.end : nil, g[1] == "last" ? "from \(day(s.start)) to \(day(s.end.addingTimeInterval(-1)))" : "since \(day(s.start))") }
        } else if let g = take(#"(?:from |in )?(?:the )?(?:last|past)\s+(\d{1,3})\s+(day|week|month|year)s?"#), let n = Int(g[1]) {
            let unit: Calendar.Component = g[2] == "day" ? .day : g[2] == "week" ? .weekOfYear : g[2] == "month" ? .month : .year
            if let d = cal.date(byAdding: unit, value: -n, to: now) { range(d, nil, "since \(day(d))") }
        } else if let g = take(#"(before|after|since)\s+(20\d\d|19\d\d)"#), let y = Int(g[2]), let d = cal.date(from: DateComponents(year: g[1] == "after" ? y + 1 : y, month: 1, day: 1)) {
            g[1] == "before" ? range(nil, d, "from before \(y)") : range(d, nil, "since \(day(d))")
        } else if let g = take("(?:from |in )?(\(monthPattern))(?:\\s+(20\\d\\d))?"), let m = months.firstIndex(where: { $0.hasPrefix(g[1]) }) {
            let this = cal.dateComponents([.year, .month], from: now)
            // "November" means the most recent one.
            let y = Int(g[2]) ?? ((m + 1) > (this.month ?? 12) ? (this.year ?? 0) - 1 : this.year ?? 0)
            if let d = cal.date(from: DateComponents(year: y, month: m + 1)), let s = cal.dateInterval(of: .month, for: d) { range(s.start, s.end, "from \(months[m].capitalized) \(y)") }
        } else if let g = take(#"(?:from |in )(20\d\d|19\d\d)"#), let y = Int(g[1]), let d = cal.date(from: DateComponents(year: y, month: 1)), let s = cal.dateInterval(of: .year, for: d) {
            range(s.start, s.end, "from \(y)")
        }

        // A website anywhere in the sentence is where it came from.
        if let g = take(#"(?:from |downloaded from )?((?:[a-z0-9-]+\.)+(?:com|org|net|io|in|co|us|uk|de|fr|app|dev|gov|edu|info|me|eu|ca|au))"#) {
            q.source = g[1]; q.understood.append("downloaded from \(g[1])")
        }
        if take("(?:screenshots?|screen shots?)") != nil { q.screenshots = true; q.understood.append("screenshots") }

        for w in t.split(whereSeparator: \.isWhitespace).map(String.init) {
            if let g = kinds[w] { if !q.groups.contains(g) { q.groups.append(g); q.understood.append(g == .pdfs ? "PDFs" : g.rawValue.lowercased()) } }
            else if !filler.contains(w), w.count > 1 || w.first?.isNumber == true { q.words.append(w.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’"))) }
        }
        q.words.removeAll(where: \.isEmpty)
        if !q.words.isEmpty { q.understood.append("with \(q.words.map { "“\($0)”" }.joined(separator: " and ")) in the name or text") }
        return q
    }

    /// The Spotlight search. Anything typed is escaped, so it can only ever be text to look for.
    public var predicate: String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "*", with: "\\*") }
        func time(_ d: Date) -> String { "$time.iso(\(ISO8601DateFormatter().string(from: d)))" }
        var parts = ["kMDItemContentTypeTree != \"public.folder\""]
        if !groups.isEmpty { parts.append("(" + groups.flatMap(\.extensions).map { "kMDItemFSName == \"*.\($0)\"c" }.joined(separator: " || ") + ")") }
        if screenshots { parts.append("(kMDItemIsScreenCapture == 1 || kMDItemFSName == \"Screenshot*\"c || kMDItemFSName == \"Screen Shot*\"c)") }
        if let after { parts.append("kMDItemFSCreationDate >= \(time(after))") }
        if let before { parts.append("kMDItemFSCreationDate < \(time(before))") }
        if let minBytes { parts.append("kMDItemFSSize > \(minBytes)") }
        if let maxBytes { parts.append("kMDItemFSSize < \(maxBytes)") }
        if let source { parts.append("kMDItemWhereFroms == \"*\(esc(source))*\"c") }
        for w in words { parts.append("(kMDItemFSName == \"*\(esc(w))*\"cd || kMDItemTextContent == \"\(esc(w))*\"cd)") }
        return parts.joined(separator: " && ")
    }

    public struct Found: Sendable {
        public let files: [FindingItem]
        /// Files whose name didn't match but whose text did, according to Spotlight.
        public let fromText: Int
        /// False when Spotlight didn't answer, so text inside files wasn't searched.
        public let searchedText: Bool
        public let hitLimit: Bool

        public init(files: [FindingItem], fromText: Int, searchedText: Bool, hitLimit: Bool) {
            self.files = files
            self.fromText = fromText
            self.searchedText = searchedText
            self.hitLimit = hitLimit
        }
    }

    static let skip: Set<String> = ["node_modules", "Pods", "DerivedData", "build", "dist", "vendor", "target", "venv", "site-packages", "Library"]

    /// Checks one file itself, without Spotlight. Source and screenshot checks come last because they open the file.
    func matches(_ path: String, created: Date?, size: Int64, source find: (String) -> DownloadSource?) -> Bool {
        if !groups.isEmpty, !groups.contains(FileGroup.of(path)) { return false }
        if let after { guard let created, created >= after else { return false } }
        if let before { guard let created, created < before else { return false } }
        if let minBytes, size <= minBytes { return false }
        if let maxBytes, size >= maxBytes { return false }
        let name = (path as NSString).lastPathComponent
        if !words.allSatisfy({ name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) { return false }
        if screenshots {
            let ext = (path as NSString).pathExtension.lowercased()
            guard ["png", "jpg", "jpeg", "heic"].contains(ext), SensitiveScanner.isScreenshot(path, ext: ext) else { return false }
        }
        if let source { guard let site = find(path)?.site, site == source || site.hasSuffix("." + source) else { return false } }
        return true
    }

    /// Looks through your folders directly, because Spotlight's list is often incomplete, then adds
    /// files whose text matches, which only Spotlight knows.
    public func run(in folder: String = NSHomeDirectory(), limit: Int = 300) async -> Found {
        guard !isEmpty else { return Found(files: [], fromText: 0, searchedText: true, hitLimit: false) }
        var paths = await Task.detached { walk(folder) }.value
        var text = 0, asked = true
        if !words.isEmpty {
            let r = await Shell.run("/usr/bin/mdfind", ["-onlyin", folder, predicate], timeout: 20, captureStderr: false)
            asked = r.ok && !r.timedOut
            let known = Set(paths)
            let extra = r.out.split(separator: "\n").map(String.init).filter { (p: String) -> Bool in
                guard p.hasPrefix(folder + "/"), !known.contains(p) else { return false }
                let folders = p.dropFirst(folder.count).split(separator: "/").dropLast()
                return !folders.contains { $0.hasPrefix(".") || Self.skip.contains(String($0)) }
            }
            text = extra.count
            paths += extra
        }
        let files = paths.map { Organiser.item($0, note: "") }.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        return Found(files: Array(files.prefix(limit)), fromText: text, searchedText: asked, hitLimit: files.count > limit)
    }

    func walk(_ folder: String, source: (String) -> DownloadSource? = { TrustCheck.downloadSource(for: $0, quarantineDB: TrustCheck.defaultQuarantineDB) }) -> [String] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .creationDateKey]
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        while let url = e.nextObject() as? URL {
            if Self.skip.contains(url.lastPathComponent) { e.skipDescendants(); continue }
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            if matches(url.path, created: v.creationDate, size: Int64(v.fileSize ?? 0), source: source) { out.append(url.path) }
        }
        return out
    }
}
#endif
