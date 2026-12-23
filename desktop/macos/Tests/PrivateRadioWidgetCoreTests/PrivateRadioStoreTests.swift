import Foundation
import Testing
@testable import PrivateRadioWidgetCore

@Test @MainActor func storeBootstrapLoadsLyricsAndComment() async {
    let track = Track(title: "So Easy", artist: "Olivia Dean", album: "The Art of Loving", durationMs: 188_000)
    let local = CoreLocalAgent(playerStates: [
        PlayerState(appRunning: true, playerState: "playing", currentTrack: track, positionMs: 4_000, automationAvailable: true, accessibilityAvailable: true)
    ])
    local.lyricsResponse = LyricsResponse(
        trackKey: "so-easy",
        status: "ok",
        source: "lrclib",
        track: LyricsTrack(title: "So Easy", artist: "Olivia Dean", album: "The Art of Loving"),
        lines: [LyricLine(timeMs: 1_000, text: "第一句"), LyricLine(timeMs: 3_000, text: "第二句")]
    )
    let core = CoreClient(sessionText: "演唱、歌词和出处已经整理好。")
    let store = PrivateRadioStore(
        localAgent: local,
        core: core,
        nowMilliseconds: { 5_000 }
    )

    await store.bootstrap()

    #expect(store.state.localPlayer.currentTrack?.title == "So Easy")
    #expect(store.state.lyrics.lines.map(\.text) == ["第一句", "第二句"])
    #expect(store.state.stationIssue?.recommendationText == "演唱、歌词和出处已经整理好。")
    #expect(core.createdSessionCount == 1)

    let manualCandidate = LyricsCandidate(
        id: "manual-1",
        source: "netease",
        searchMode: "synced",
        track: LyricsTrack(title: "So Easy", artist: "Olivia Dean", album: "The Art of Loving"),
        lines: [LyricLine(timeMs: 2_000, text: "手动确认的正确歌词")]
    )
    local.lyricsSearchResponse = LyricsSearchResponse(status: "ok", candidates: [manualCandidate])
    store.openLyricsSearch()
    await store.searchLyricsCandidates()
    await store.applyLyricsCandidate(at: 0)

    #expect(local.cachedCandidate == manualCandidate)
    #expect(local.cachedTrack == track)
    #expect(store.state.lyrics.lines.map(\.text) == ["手动确认的正确歌词"])
}

@Test @MainActor func storeRegeneratesOnTrackChangeButNotInLyricsOnlyMode() async {
    let first = Track(title: "First", artist: "Artist", album: "A", durationMs: 100_000)
    let second = Track(title: "Second", artist: "Artist", album: "B", durationMs: 101_000)
    let local = CoreLocalAgent(playerStates: [
        PlayerState(appRunning: true, playerState: "playing", currentTrack: first, positionMs: 1_000, automationAvailable: true, accessibilityAvailable: true),
        PlayerState(appRunning: true, playerState: "playing", currentTrack: second, positionMs: 1_000, automationAvailable: true, accessibilityAvailable: true),
        PlayerState(appRunning: true, playerState: "playing", currentTrack: first, positionMs: 1_000, automationAvailable: true, accessibilityAvailable: true)
    ])
    let core = CoreClient(sessionText: "新的点评")
    let store = PrivateRadioStore(
        localAgent: local,
        core: core,
        nowMilliseconds: { 2_000 }
    )
    await store.refreshLocalPlayerState()
    store.markCurrentTrackAsLastIssueTrack()
    store.state.loading = false

    await store.pollPlayerStateOnce()
    #expect(core.createdSessionCount == 1)

    store.setLyricsOnlyMode(true)
    await store.pollPlayerStateOnce()
    #expect(core.createdSessionCount == 1)
}

@Test @MainActor func storeHandlesSeamlessMusicTransitionAndIgnoresStalePreviousPoll() async {
    let first = Track(title: "Fever", artist: "ONE OK ROCK", album: "Ambitions", durationMs: 217_527)
    let second = Track(title: "咲き誇れ", artist: "YOASOBI", album: "咲き誇れ - Single", durationMs: 246_850)
    let local = CoreLocalAgent(playerStates: [
        PlayerState(appRunning: true, playerState: "playing", currentTrack: first, positionMs: 215_180, automationAvailable: true, accessibilityAvailable: false),
        // Stale AppleScript poll right after seamless crossfade notification: still reports first track
        PlayerState(appRunning: true, playerState: "playing", currentTrack: first, positionMs: 1_857, automationAvailable: true, accessibilityAvailable: false),
        // Next poll catches up to incoming track mid-intro
        PlayerState(appRunning: true, playerState: "playing", currentTrack: second, positionMs: 2_584, automationAvailable: true, accessibilityAvailable: false)
    ])
    let core = CoreClient(sessionText: "无缝切歌后的新点评")
    let clock = TestClock(10_000)
    let store = PrivateRadioStore(
        localAgent: local,
        core: core,
        nowMilliseconds: { clock.nowMs }
    )

    await store.refreshLocalPlayerState()
    store.markCurrentTrackAsLastIssueTrack()
    store.nudgeLyrics(by: 2_000)
    #expect(store.state.lyricOffsetMs == 2_000)

    let parsed = SystemMusicPlayerNotification.parse(userInfo: [
        "Player State": "Playing",
        "Name": "咲き誇れ",
        "Artist": "YOASOBI",
        "Album": "咲き誇れ - Single",
        "Total Time": NSNumber(value: 246_850)
    ])
    #expect(parsed != nil)

    clock.nowMs = 10_500
    await store.handleSystemMusicNotification(parsed!)
    #expect(store.state.localPlayer.currentTrack?.title == "咲き誇れ")
    #expect(store.state.lyricOffsetMs == 0)

    // Stale poll with previous track within transition guard window must not overwrite incoming track
    clock.nowMs = 10_900
    await store.refreshLocalPlayerState()
    #expect(store.state.localPlayer.currentTrack?.title == "咲き誇れ")

    // Subsequent poll with incoming track updates exact crossfade entry position
    clock.nowMs = 11_400
    await store.refreshLocalPlayerState()
    #expect(store.state.localPlayer.currentTrack?.title == "咲き誇れ")
    #expect(store.state.localPlayer.positionMs == 2_584)
}

@MainActor
private final class TestClock {
    var nowMs: Double
    init(_ nowMs: Double) {
        self.nowMs = nowMs
    }
}

private final class CoreLocalAgent: LocalAgentClientProtocol, @unchecked Sendable {
    var playerStates: [PlayerState]
    var lyricsResponse = LyricsResponse.noLyrics(message: "没有歌词")
    var lyricsSearchResponse = LyricsSearchResponse(status: "no_lyrics", candidates: [], message: "")
    var cachedCandidate: LyricsCandidate?
    var cachedTrack: Track?

    init(playerStates: [PlayerState]) {
        self.playerStates = playerStates
    }

    func desktopSummary() async throws -> [DesktopAppSummary] { [] }
    func snapshotStatus() async throws -> SnapshotMeta { SnapshotMeta(ready: true, version: 2) }
    func importLibrary() async throws -> ImportLibraryResult { ImportLibraryResult(status: "imported") }
    func libraryTracks(limit: Int) async throws -> [LibraryTrack] { [] }
    func playerState() async throws -> PlayerState {
        if playerStates.count > 1 {
            return playerStates.removeFirst()
        }
        return playerStates.first ?? PlayerState()
    }
    func sendPlayerControl(_ control: PlayerControl) async throws -> PlayerControlResponse {
        PlayerControlResponse(status: "ok", resolution: control.rawValue, message: "ok")
    }
    func lyrics(for track: Track) async throws -> LyricsResponse { lyricsResponse }
    func searchLyrics(title: String, artist: String, durationSeconds: Int?, limit: Int) async throws -> LyricsSearchResponse {
        lyricsSearchResponse
    }
    func cacheLyrics(_ candidate: LyricsCandidate, for track: Track) async throws -> LyricsResponse {
        cachedCandidate = candidate
        cachedTrack = track
        return LyricsResponse(
            trackKey: stationIssueTrackKey(track),
            status: "ok",
            source: "manual",
            searchMode: candidate.searchMode,
            track: candidate.track,
            lines: candidate.lines
        )
    }
}

private final class CoreClient: CoreClientProtocol, @unchecked Sendable {
    let sessionText: String
    var createdSessionCount = 0

    init(sessionText: String) {
        self.sessionText = sessionText
    }

    func resolveContext(_ request: ContextResolveRequest) async throws -> ContextSnapshot {
        ContextSnapshot(
            sceneLabels: ["此刻电台"],
            calendarLoad: request.calendarLoad,
            desktopSummary: request.desktopSummary,
            tasteAnchors: [],
            listeningSnapshot: request.listeningSnapshot
        )
    }

    func createRadioSession(context: ContextSnapshot) async throws -> RadioSessionResponse {
        createdSessionCount += 1
        return RadioSessionResponse(
            sessionId: "radio_\(createdSessionCount)",
            conversationId: "conv",
            currentScene: context.sceneLabels,
            stationIssue: StationIssue.nativeFallback(recommendationText: sessionText)
        )
    }

    func streamDJComment(sessionId: String) -> AsyncStream<DJCommentStreamEvent> {
        AsyncStream { $0.finish() }
    }
}
