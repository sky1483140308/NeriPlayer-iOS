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
/// For YRC we fall back to line timing with rich text preserved; full per-word
/// karaoke animation is a stretch goal — line highlighting works reliably.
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
    /// YRC format: [t:ms,duration](char)(char,t)...  We extract the line start
    /// time and plain text. Each character keeps its own timing in `words` for
    /// future per-word highlighting; currently line-level highlight is used.
    static func parseYRC(_ yrc: String?) -> [LyricLine] {
        guard let yrc, !yrc.isEmpty else { return [] }
        var lines: [LyricLine] = []
        for rawLine in yrc.split(separator: "\n") {
            let line = String(rawLine)
            guard line.hasPrefix("[t:") else { continue }
            guard let close = line.firstIndex(of: "]") else { continue }
            let tag = String(line[line.index(line.startIndex, offsetBy: 3)..<close])
            guard let timeMs = Int64(tag.trimmingCharacters(in: .whitespaces)) else { continue }
            let body = String(line[line.index(after: close)...])
            let words = parseYRCWords(body)
            let text = words.isEmpty ? stripYRCMarkup(body) : words.map { $0.text }.joined()
            if !text.isEmpty {
                lines.append(LyricLine(timeMs: timeMs, text: text, translation: nil, words: words))
            }
        }
        return lines.sorted { $0.timeMs < $1.timeMs }
    }

    /// Extracts `(字,offset,duration)` word-level timings from a YRC line body.
    private static func parseYRCWords(_ body: String) -> [LyricWord] {
        var words: [LyricWord] = []
        var i = body.startIndex
        while i < body.endIndex {
            if body[i] == "(", let close = body[i...].firstIndex(of: ")") {
                let content = String(body[body.index(after: i)..<close])
                let parts = content.split(separator: ",")
                if let character = parts.first, !character.isEmpty {
                    let offset = parts.count > 1 ? Int64(parts[1]) ?? 0 : 0
                    let duration = parts.count > 2 ? Int64(parts[2]) ?? 0 : 0
                    words.append(LyricWord(text: String(character), offsetMs: offset, durationMs: duration))
                }
                i = body.index(after: close)
            } else {
                let character = String(body[i])
                if !character.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    words.append(LyricWord(text: character, offsetMs: 0, durationMs: 0))
                }
                i = body.index(after: i)
            }
        }
        return words
    }

    private static func stripYRCMarkup(_ body: String) -> String {
        var result = ""
        var i = body.startIndex
        while i < body.endIndex {
            let ch = body[i]
            if ch == "(" {
                // find matching ')'
                if let close = body[i...].firstIndex(of: ")") {
                    let content = String(body[body.index(after: i)..<close])
                    // word format: 字,offset,duration  -> take first component
                    let word = content.split(separator: ",").first.map(String.init) ?? ""
                    result += word
                    i = body.index(after: close)
                    continue
                }
            }
            result.append(ch)
            i = body.index(after: i)
        }
        return result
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
