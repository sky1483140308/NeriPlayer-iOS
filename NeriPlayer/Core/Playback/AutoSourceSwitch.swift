import Foundation

/// 网易云无法播放时的替代音源匹配规则，逐条对齐原版 NeriPlayer：
/// - `PlayerManagerNeteaseAutoSourceSwitch.kt`（B 站自动换源查询、评分、选页、接受阈值）
/// - `PlayerManagerNeteaseLocalFallback.kt`（本地曲库匹配：时长容差 8s，标题/歌手精确匹配）
/// - `PlaybackThresholds.kt` 等失败重试与连续失败策略
enum AutoSourceSwitch {

    /// 原版 NETEASE_AUTO_SOURCE_SEARCH_LIMIT：每个查询最多取评分最高的 6 个候选
    static let searchLimit = 6
    /// 原版 NETEASE_AUTO_SOURCE_MIN_ACCEPT_SCORE：候选 + 分 P 得分低于 70 不接受
    static let minAcceptScore = 70
    /// 原版 NETEASE_AUTO_SOURCE_FALLBACK_LIMIT：除主候选外最多保留 2 个备用候选
    static let fallbackLimit = 2
    /// 原版 SONG_URL_RESOLUTION_RETRY_COUNT：瞬时失败最多重试 5 次
    static let transientRetryCount = 5
    /// 原版 MAX_CONSECUTIVE_FAILURES：连续播放失败上限
    static let maxConsecutiveFailures = 10
    /// 原版 NETEASE_LOCAL_FALLBACK_DURATION_TOLERANCE_MS：本地匹配时长容差 8 秒
    static let localDurationToleranceMs = 8_000

    // MARK: - 查询与时长筛选

    /// 原版 buildNeteaseAutoSourceQueries：`歌名 歌手`、`歌手 歌名`、`歌名`，去重并规范化空白。
    static func buildQueries(for track: Track) -> [String] {
        let title = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [String] = []
        for raw in ["\(title) \(artist)", "\(artist) \(title)", title] {
            let normalized = normalizeQuery(raw)
            if !normalized.isEmpty && !out.contains(normalized) {
                out.append(normalized)
            }
        }
        return out
    }

    private static func normalizeQuery(_ value: String) -> String {
        value.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// 原版 durationFilterForBiliSearch：按歌曲时长选择 B 站搜索时长筛选档位。
    static func durationFilter(durationMs: Int?) -> Int {
        let durationSec = (durationMs ?? 0) / 1000
        if durationSec <= 0 { return 0 }
        if durationSec < 10 * 60 { return 1 }
        if durationSec < 30 * 60 { return 2 }
        if durationSec < 60 * 60 { return 3 }
        return 4
    }

    // MARK: - 评分（原版 scoreNeteaseAutoBiliText / durationSimilarityScore）

    static func score(track: Track, title: String, author: String, durationSec: Int) -> Int {
        let normalizedTitle = normalizeText(title)
        let normalizedAuthor = normalizeText(author)
        let titleHit = containsText(normalizedTitle, track.name)
        let artistHit = containsText(normalizedTitle, track.artist) || containsText(normalizedAuthor, track.artist)

        var score = 0
        if titleHit {
            score += 55
        } else {
            score += tokenOverlapScore(normalizedTitle, track.name)
        }
        if !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, artistHit {
            score += 25
        }
        score += durationSimilarityScore(originalDurationMs: track.durationMs ?? 0, candidateDurationSec: durationSec)
        return score
    }

    private static func durationSimilarityScore(originalDurationMs: Int, candidateDurationSec: Int) -> Int {
        if originalDurationMs <= 0 || candidateDurationSec <= 0 { return 0 }
        let candidateDurationMs = Int64(candidateDurationSec) * 1000
        let diffMs = abs(candidateDurationMs - Int64(originalDurationMs))
        if diffMs <= 8_000 { return 30 }
        if diffMs <= 20_000 { return 22 }
        if diffMs <= 45_000 { return 12 }
        if candidateDurationMs > Int64(originalDurationMs) * 2 { return -15 }
        return 0
    }

    /// 原版 normalizeAutoSourceText：小写，非字母数字替换为空格，压缩空白。
    static func normalizeText(_ value: String) -> String {
        let lowered = value.lowercased()
        let space = Unicode.Scalar(UInt8(32))
        var out = String.UnicodeScalarView()
        var lastSpace = true
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.append(scalar)
                lastSpace = false
            } else if !lastSpace {
                out.append(space)
                lastSpace = true
            }
        }
        var result = String(out).trimmingCharacters(in: .whitespaces)
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        return result
    }

    private static func compactText(_ value: String) -> String {
        normalizeText(value).replacingOccurrences(of: " ", with: "")
    }

    private static func containsText(_ normalizedText: String, _ rawNeedle: String) -> Bool {
        let needle = compactText(rawNeedle)
        if needle.count < 2 { return false }
        return normalizedText.replacingOccurrences(of: " ", with: "").contains(needle)
    }

    private static func tokenOverlapScore(_ normalizedText: String, _ rawNeedle: String) -> Int {
        let tokens = normalizeText(rawNeedle).split(separator: " ").map(String.init).filter { $0.count >= 2 }
        if tokens.isEmpty { return 0 }
        let hits = tokens.filter { normalizedText.contains($0) }.count
        if hits == tokens.count { return 35 }
        if hits > 0 { return 18 }
        return 0
    }

    // MARK: - B 站候选筛选
    struct PageMatch {
        let page: BilibiliAPI.VideoPageInfo
        let score: Int
    }

    /// 原版 selectNeteaseAutoBiliCandidate + selectNeteaseAutoBiliPage：
    /// 候选得分（搜索结果的标题/UP 主/时长）加上分 P 得分（`分P标题 视频标题` / UP 主 / 分 P 时长），取得分最高的分 P。
    static func selectPage(track: Track,
                           candidate: BiliVideo,
                           videoTitle: String,
                           ownerName: String,
                           pages: [BilibiliAPI.VideoPageInfo]) -> PageMatch? {
        let candidateScore = score(track: track, title: candidate.name, author: candidate.author,
                                   durationSec: candidate.durationSeconds ?? 0)
        var best: PageMatch?
        for page in pages where !page.cid.isEmpty {
            let pageScore = score(track: track,
                                  title: "\(page.part) \(videoTitle)",
                                  author: ownerName,
                                  durationSec: page.durationSec)
            let total = candidateScore + pageScore
            if best == nil || total > best!.score {
                best = PageMatch(page: page, score: total)
            }
        }
        return best
    }

    /// 对搜索结果按候选得分降序排序并取前 N 个。
    static func rankCandidates(_ candidates: [BiliVideo], for track: Track) -> [BiliVideo] {
        candidates
            .map { (video: $0, score: score(track: track, title: $0.name, author: $0.author,
                                             durationSec: $0.durationSeconds ?? 0)) }
            .sorted { $0.score > $1.score }
            .prefix(searchLimit)
            .map { $0.video }
    }

    // MARK: - 本地曲库匹配（原版 selectNeteaseLocalFallbackCandidates）
    /// 仅当时长均有效且相差 ≤ 8 秒才算匹配；标题必须一致（iOS 本地文件名可能带歌手前缀，放宽为包含歌名），
    /// 指定歌手时必须出现在文件名中；结果按时长接近程度排序。
    static func selectLocalFallbackCandidates(track: Track, localTracks: [Track]) -> [Track] {
        let targetDuration = track.durationMs ?? 0
        guard targetDuration > 0 else { return [] }
        let targetTitle = compactText(track.name)
        guard !targetTitle.isEmpty else { return [] }
        let targetArtist = compactText(track.artist)
        let artists = track.artist
            .split(whereSeparator: { "/、,&，".contains($0) })
            .map { compactText(String($0)) }
            .filter { !$0.isEmpty }

        let matched = localTracks.filter { candidate in
            guard candidate.channelId == SourceRegistry.localId else { return false }
            let localDuration = candidate.durationMs ?? 0
            guard localDuration > 0 else { return false }
            if abs(localDuration - targetDuration) > localDurationToleranceMs { return false }
            let localTitle = compactText(candidate.name)
            guard !localTitle.isEmpty else { return false }
            let titleOK = localTitle == targetTitle || localTitle.contains(targetTitle)
            guard titleOK else { return false }
            if targetArtist.isEmpty { return true }
            // 文件名包含歌手，或任一分隔后的歌手名命中
            if localTitle.contains(targetArtist) { return true }
            return artists.contains(where: { localTitle.contains($0) })
        }
        return matched.sorted { a, b in
            abs((a.durationMs ?? 0) - targetDuration) < abs((b.durationMs ?? 0) - targetDuration)
        }
    }
}
