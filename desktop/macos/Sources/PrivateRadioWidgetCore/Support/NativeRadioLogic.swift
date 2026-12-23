import Foundation

public func resolvePreviousPlayerAction(positionMs: Double, thresholdMs: Double = 3_000) -> PlayerControl {
    safeMilliseconds(positionMs) > safeMilliseconds(thresholdMs) ? .restart : .previous
}

public func estimatePlaybackPosition(
    positionMs: Double,
    playerState: String,
    observedAtMs: Double,
    nowMs: Double,
    durationMs: Double
) -> Double {
    let position = safeMilliseconds(positionMs)
    let duration = safeMilliseconds(durationMs)
    let elapsed = playerState == "playing" ? max(0, safeMilliseconds(nowMs) - safeMilliseconds(observedAtMs)) : 0
    let estimated = position + elapsed
    return duration > 0 ? min(estimated, duration) : estimated
}

public func buildPlaybackProgress(positionMs: Double, durationMs: Double) -> PlaybackProgress {
    let position = safeMilliseconds(positionMs)
    let duration = safeMilliseconds(durationMs)
    let percent = duration > 0 ? max(0, min(100, (position / duration * 1_000).rounded() / 10)) : 0
    return PlaybackProgress(percent: percent)
}

public func formatPlaybackTimestamp(_ milliseconds: Double) -> String {
    let totalSeconds = Int(safeMilliseconds(milliseconds) / 1_000)
    let hours = totalSeconds / 3_600
    let minutes = (totalSeconds % 3_600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%02d:%02d", minutes, seconds)
}

public func formatRemainingTimestamp(positionMs: Double, durationMs: Double) -> String {
    let duration = safeMilliseconds(durationMs)
    guard duration > 0 else {
        return "−00:00"
    }
    let remaining = max(0, duration - safeMilliseconds(positionMs))
    return "−" + formatPlaybackTimestamp(remaining)
}

public func formatTrackSubtitle(artist: String?, album: String?, appRunning: Bool) -> String {
    let cleanArtist = (artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanAlbum = (album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanArtist.isEmpty && !cleanAlbum.isEmpty {
        return "\(cleanArtist) — \(cleanAlbum)"
    }
    if !cleanArtist.isEmpty {
        return cleanArtist
    }
    if !cleanAlbum.isEmpty {
        return cleanAlbum
    }
    return appRunning ? "等待播放" : "Music 未运行"
}

public enum PlaybackStatusKind: Equatable, Sendable {
    case playingBars
    case paused
    case stopped
}

public func playbackStatusKind(playerState: String, isPlaying: Bool) -> PlaybackStatusKind {
    if isPlaying {
        return .playingBars
    }
    return playerState == "paused" ? .paused : .stopped
}

public func estimateLyricPosition(
    positionMs: Double,
    offsetMs: Double,
    playerState: String,
    observedAtMs: Double,
    nowMs: Double,
    durationMs: Double
) -> Double {
    let elapsed = playerState == "playing" ? max(0, safeMilliseconds(nowMs) - safeMilliseconds(observedAtMs)) : 0
    let estimated = max(0, safeMilliseconds(positionMs) + elapsed + offsetMs)
    let duration = safeMilliseconds(durationMs)
    return duration > 0 ? min(estimated, duration) : estimated
}

public func visibleLyrics(lines: [LyricLine], positionMs: Double) -> [VisibleLyricLine] {
    let safeLines = lines.filter { !$0.text.isEmpty }
    guard !safeLines.isEmpty else {
        return []
    }

    var currentIndex = 0
    for (index, line) in safeLines.enumerated() {
        if Double(line.timeMs) <= positionMs {
            currentIndex = index
        } else {
            break
        }
    }

    let placeholder = VisibleLyricLine(isPlaceholder: true)
    let previous = safeLines.indices.contains(currentIndex - 1)
        ? VisibleLyricLine(timeMs: safeLines[currentIndex - 1].timeMs, text: safeLines[currentIndex - 1].text)
        : placeholder
    let current = VisibleLyricLine(timeMs: safeLines[currentIndex].timeMs, text: safeLines[currentIndex].text, isActive: true)
    let next = safeLines.indices.contains(currentIndex + 1)
        ? VisibleLyricLine(timeMs: safeLines[currentIndex + 1].timeMs, text: safeLines[currentIndex + 1].text)
        : placeholder

    return [previous, current, next]
}

public func staticLyrics(lines: [LyricLine]) -> [VisibleLyricLine] {
    lines
        .filter { !$0.text.isEmpty }
        .map { VisibleLyricLine(text: $0.text) }
}

public func stationIssueTrackKey(_ track: Track?) -> String {
    guard let track,
          !track.title.isEmpty,
          !track.artist.isEmpty else {
        return ""
    }
    return [
        track.title,
        track.artist,
        track.album,
        String(track.durationMs ?? 0)
    ].joined(separator: "\u{0}").lowercased()
}

public func lyricsTrackKey(_ track: Track?) -> String {
    stationIssueTrackKey(track)
}

public func shouldRegenerateStationIssue(
    previousTrackKey: String,
    nextTrackKey: String,
    loading: Bool,
    streaming: Bool
) -> Bool {
    if loading || streaming || nextTrackKey.isEmpty {
        return false
    }
    return previousTrackKey != nextTrackKey
}

public func shouldCreateStationIssue(for track: Track?, lyricsOnly: Bool) -> Bool {
    !lyricsOnly && !stationIssueTrackKey(track).isEmpty
}

public func buildListeningSnapshot(_ playerState: PlayerState) -> ListeningSnapshot {
    let track = playerState.currentTrack
    let isPlaying = playerState.playerState == "playing" && track != nil
    return ListeningSnapshot(
        appRunning: playerState.appRunning,
        isPlaying: isPlaying,
        playerState: playerState.playerState,
        summary: isPlaying ? "正在听 \(track?.artist ?? "当前艺人")" : "当前未播放",
        detail: isPlaying ? (track?.title ?? "播放信息同步中") : "等待 Music 同步当前歌曲",
        title: track?.title,
        artist: track?.artist,
        album: track?.album,
        currentTrack: track
    )
}

public func nowPlayingArtworkSource(track: Track?) -> String {
    guard let track else {
        return ""
    }
    return track.artworkDataUrl ?? ""
}

public func buildMiniRecommendations(stationIssue: StationIssue?) -> MiniRecommendations {
    let issue = stationIssue ?? StationIssue.nativeFallback()
    let primarySong = issue.sections.lazy.flatMap(\.songs).first ?? StationIssue.nativeFallback().sections[0].songs[0]
    let portrait = issue.songPortrait.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? fallbackSongPortrait(recommendationText: issue.recommendationText, artist: "")
        : issue.songPortrait
    return MiniRecommendations(recommendationText: issue.recommendationText, primarySong: normalizedSong(primarySong), songPortrait: portrait)
}

public func songPortraitDisplayObservations(_ portrait: SongPortrait) -> [SongPortraitObservation] {
    let supportedLabels = Set(["演唱", "歌词", "出处"])
    var seenLabels = Set<String>()
    let observations = portrait.observations.compactMap { observation -> SongPortraitObservation? in
        let label = observation.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard supportedLabels.contains(label), !seenLabels.contains(label), !text.isEmpty else {
            return nil
        }
        seenLabels.insert(label)
        return SongPortraitObservation(label: label, text: text)
    }
    if observations.count >= 3 {
        return Array(observations.prefix(3))
    }
    let fallback = fallbackSongPortrait(recommendationText: portrait.headline, artist: portrait.artist.name).observations
    var merged = observations
    for observation in fallback where !seenLabels.contains(observation.label) {
        merged.append(observation)
        seenLabels.insert(observation.label)
        if merged.count == 3 {
            break
        }
    }
    return merged
}

public func fallbackSongPortrait(recommendationText: String, artist: String) -> SongPortrait {
    let trimmedText = recommendationText.trimmingCharacters(in: .whitespacesAndNewlines)
    let headline = firstSentence(trimmedText.isEmpty ? "这首歌的演唱与情感表达正在整理。" : trimmedText)
    let artistName = artist.trimmingCharacters(in: .whitespacesAndNewlines)
    let insight = artistName.isEmpty
        ? "歌手的演唱技巧和情感表达已合并到点评中。"
        : "\(artistName) 的演唱技巧和情感表达已合并到点评中。"
    return SongPortrait(
        accent: "近",
        headline: headline,
        observations: [
            SongPortraitObservation(label: "演唱", text: "暂未完成对歌手声线、气息、咬字、力度和情绪处理的可靠分析。"),
            SongPortraitObservation(label: "歌词", text: "暂未核实到足够可靠的歌词内容，无法准确概括其叙事与情感大意。"),
            SongPortraitObservation(label: "出处", text: "暂未核实到这首歌与动漫或电视剧的可靠关联。")
        ],
        artist: SongPortraitArtist(name: artistName, insight: insight)
    )
}

public func firstSentence(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return ""
    }
    let chineseEnders = Set<Character>(["。", "！", "？"])
    if let index = trimmed.firstIndex(where: { chineseEnders.contains($0) }) {
        return headlineWithLimit(String(trimmed[...index]))
    }
    let englishEnders = Set<Character>([".", "!", "?"])
    if let index = trimmed.firstIndex(where: { englishEnders.contains($0) }) {
        return headlineWithLimit(String(trimmed[...index]))
    }
    return headlineWithLimit(trimmed + "。")
}

private func headlineWithLimit(_ value: String, limit: Int = 80) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > limit else {
        return trimmed
    }
    return String(trimmed.prefix(limit)) + "。"
}

public func mergeStationIssueText(_ issue: StationIssue?, text: String) -> StationIssue {
    var nextIssue = issue ?? StationIssue.nativeFallback()
    nextIssue.recommendationText = text
    return nextIssue
}

public func inferCalendarLoad(desktopApps: [DesktopAppSummary]) -> String {
    if desktopApps.contains(where: { $0.appName == "飞书" && $0.dwellSeconds >= 300 }) {
        return "meeting_soon"
    }
    return "focus_block"
}

private func normalizedSong(_ song: RecommendationSong) -> RecommendationSong {
    RecommendationSong(
        id: song.id,
        title: song.title.isEmpty ? "Unknown Track" : song.title,
        artist: song.artist.isEmpty ? "Unknown Artist" : song.artist,
        album: song.album,
        artwork: song.artwork.isEmpty ? defaultArtworkURL : song.artwork,
        reason: song.reason,
        sourceType: song.sourceType
    )
}

private func safeMilliseconds(_ value: Double) -> Double {
    value.isFinite ? max(0, value) : 0
}
