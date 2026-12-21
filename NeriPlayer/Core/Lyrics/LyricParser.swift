import Foundation

/// A single word inside a YRC (karaoke) lyric line.
struct LyricWord: Identifiable, Equatable, Sendable {
    let id = UUID()
    let text: String
    /// Offset from the beginning of the line, in milliseconds.
    let offsetMs: Int64
    let durationMs: Int64
}

/// A single lyric line with timing.
struct LyricLine: Identifiable, Equatable {
    let id = UUID()
    let timeMs: Int64
    let text: String
    let translation: String?
    /// Non-empty for YRC lyrics; used by the word-synchronised karaoke view.
    var words: [LyricWord] = []
}

/// Parses LRC (line-synced) and YRC (Karaoke word-synced) lyrics.
/// Netease YRC lines look like `[12580,3470](12580,250,0)难(12830,300,0)以`:
/// the header is `[absoluteStartMs,lineDurationMs]` and each word marker contains
/// its absolute start / duration / flag, followed by the word text.
enum LyricParser {

    // MARK: - LRC
    static func parseLRC(_ lrc: String?, translated: String? = nil) -> [LyricLine] {
        guard let lrc, !lrc.isEmpty else { return [] }
        let translations = parseLRCTimeMap(translated ?? "")
        var lines: [LyricLine] = []

        for rawLine in lrc.split(separator: "\n") {
            let line = String(rawLine)
            guard let close = line.firstIndex(of: "]"), line.first == "[",
                  let open = line.firstIndex(of: "[") else { continue }
            let timeTag = String(line[line.index(after: open)..<close])
            guard let timeMs = parseTimeTag(timeTag) else { continue }
            let text = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            lines.append(LyricLine(timeMs: timeMs, text: text, translation: translations[timeMs]))
        }
        return lines.sorted { $0.timeMs < $1.timeMs }
    }

    private static func parseLRCTimeMap(_ lrc: String) -> [Int64: String] {
        var map: [Int64: String] = [:]
        for rawLine in lrc.split(separator: "\n") {
            let line = String(rawLine)
            guard let close = line.firstIndex(of: "]"), line.first == "[" else { continue }
            let timeTag = String(line[line.index(after: line.startIndex)..<close])
            guard let timeMs = parseTimeTag(timeTag) else { continue }
            let text = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { map[timeMs] = text }
        }
        return map
    }

    // MARK: - YRC (word-synced)
    /// Supports the real Netease YRC format `[12580,3470](12580,250,0)难(12830,300,0)以`
    /// and the older `[t:12580](难,0,250)` variant. Word offsets are normalised to be
    /// relative to the line start so the karaoke view can simply compare with `positionMs`.
    static func parseYRC(_ yrc: String?) -> [LyricLine] {
        guard let yrc, !yrc.isEmpty else { return [] }
        var lines: [LyricLine] = []
        for rawLine in yrc.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let tag = String(line[line.index(after: line.startIndex)..<close]).trimmingCharacters(in: .whitespaces)
            var start: Int64?
            if tag.hasPrefix("t:") {
                start = Int64(tag.dropFirst(2).trimmingCharacters(in: .whitespaces))
            } else {
                let parts = tag.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                start = parts.first.flatMap { Int64($0) }
            }
            guard let timeMs = start else { continue }
            let body = String(line[line.index(after: close)...])
            let words = parseYRCWords(body, lineStart: timeMs)
            let text = words.map { $0.text }.joined()
            if !text.isEmpty {
                lines.append(LyricLine(timeMs: timeMs, text: text, translation: nil, words: words))
            }
        }
        return lines.sorted { $0.timeMs < $1.timeMs }
    }

    /// `(absoluteStartMs,durationMs,flag)` markers in Netease YRC are immediately followed
    /// by the word text; legacy `(字,relativeOffset,duration)` markers contain the text.
    private static func parseYRCWords(_ body: String, lineStart: Int64) -> [LyricWord] {
        var words: [LyricWord] = []
        var i = body.startIndex
        var looseText = ""
        let markerPattern = #"\(\s*\d+\s*,\s*\d+\s*,\s*-?\d+\s*\)"#

        while i < body.endIndex {
            guard body[i] == "(", let close = body[i...].firstIndex(of: ")") else {
                let ch = String(body[i])
                if !ch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { looseText += ch }
                i = body.index(after: i)
                continue
            }
            let content = String(body[body.index(after: i)..<close])
            let parts = content.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let trimmed = parts.map { $0.trimmingCharacters(in: .whitespaces) }

            if trimmed.count >= 3, let absolute = Int64(trimmed[0]), let duration = Int64(trimmed[1]) {
                // Netease YRC: text lives AFTER the marker, up to the next marker.
                let textStart = body.index(after: close)
                let next: String.Index
                if let range = body.range(of: markerPattern, options: .regularExpression,
                                          range: textStart..<body.endIndex) {
                    next = range.lowerBound
                } else {
                    next = body.endIndex
                }
                let text = String(body[textStart..<next])
                if !text.isEmpty {
                    words.append(LyricWord(text: text,
                                           offsetMs: max(0, absolute - lineStart),
                                           durationMs: max(0, duration)))
                }
                i = next
                continue
            }

            if let character = trimmed.first, !character.isEmpty {
                // Legacy marker: (字,relativeOffset,duration).
                let offset = trimmed.count > 1 ? Int64(trimmed[1]) ?? 0 : 0
                let duration = trimmed.count > 2 ? Int64(trimmed[2]) ?? 0 : 0
                words.append(LyricWord(text: character, offsetMs: max(0, offset), durationMs: max(0, duration)))
                i = body.index(after: close)
                continue
            }

            i = body.index(after: close)
        }

        // Any plain text outside word markers (e.g. credits) is still shown.
        if !looseText.isEmpty {
            words.insert(LyricWord(text: looseText, offsetMs: 0, durationMs: 0), at: 0)
        }
        return words
    }

    // MARK: - Time tag
    /// Supports [mm:ss.xx], [mm:ss:xx], [mm:ss].
    private static func parseTimeTag(_ tag: String) -> Int64? {
        let cleaned = tag.replacingOccurrences(of: ":", with: ".")
        let parts = cleaned.split(separator: ".")
        guard parts.count >= 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]) else { return nil }
        var ms = Int64((minutes * 60 + seconds) * 1000)
        if parts.count >= 3, let frac = Double(parts[2]) {
            // third part was hundredths after a colon
            ms += Int64(frac * 10)
        }
        return ms
    }

    // MARK: - Active line lookup
    static func activeIndex(for positionMs: Int64, in lines: [LyricLine]) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].timeMs <= positionMs {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}
