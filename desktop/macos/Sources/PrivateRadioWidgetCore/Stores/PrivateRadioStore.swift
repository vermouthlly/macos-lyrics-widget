import Combine
import Foundation

public struct PrivateRadioState: Equatable, Sendable {
    public var loading = true
    public var commentStreaming = false
    public var lyricsOnly = false
    public var lyricsSearchOpen = false
    public var lyricsSearchTitle = ""
    public var lyricsSearchArtist = ""
    public var lyricsSearchStatus = "idle"
    public var lyricsSearchResults: [LyricsCandidate] = []
    public var lyricsSearchMessage = ""
    public var playerBusy = false
    public var playerMessage = ""
    public var lyricOffsetMs: Double = 0
    public var playerStateObservedAtMs: Double = 0
    public var lyricClockNowMs: Double = 0
    public var contextSnapshot: ContextSnapshot?
    public var listeningSnapshot = ListeningSnapshot()
    public var stationIssue: StationIssue?
    public var sessionId = ""
    public var desktopApps: [DesktopAppSummary] = []
    public var libraryTracks: [LibraryTrack] = []
    public var snapshotReady = false
    public var snapshotMessage = "等待 Music XML 曲库画像"
    public var localPlayer = PlayerState()
    public var lyrics = LyricsResponse(trackKey: "", status: "idle", source: "", searchMode: "", track: nil, lines: [], message: "等待当前歌曲歌词")

    public init() {}
}

@MainActor
public final class PrivateRadioStore: ObservableObject {
    @Published public var state: PrivateRadioState

    public var onWindowModeChange: ((String) -> Void)?

    private let localAgent: LocalAgentClientProtocol
    private let core: CoreClientProtocol
    private let nowMilliseconds: @MainActor () -> Double
    private var lastStationIssueTrackKey = ""
    private var inFlightIssueTrackKey = ""
    private var lastObservedTrackKey = ""
    private var issueRequestGeneration = 0
    private var lyricsRequestGeneration = 0
    private var transitionPreviousTrackKey = ""
    private var transitionTargetTrackKey = ""
    private var pendingTransitionAtMs: Double = 0
    private var lastNotifiedTrack: Track?
    private var lastNotifiedAtMs: Double = 0
    private var pollTask: Task<Void, Never>?
    private var lyricTask: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?
    private var transitionSyncTask: Task<Void, Never>?
    private var issueTask: Task<Void, Never>?

    public init(
        localAgent: LocalAgentClientProtocol,
        core: CoreClientProtocol,
        nowMilliseconds: @escaping @MainActor () -> Double = {
            Date().timeIntervalSince1970 * 1_000
        },
        initialState: PrivateRadioState = PrivateRadioState()
    ) {
        self.localAgent = localAgent
        self.core = core
        self.nowMilliseconds = nowMilliseconds
        self.state = initialState
    }

    deinit {
        pollTask?.cancel()
        lyricTask?.cancel()
        bootstrapTask?.cancel()
        transitionSyncTask?.cancel()
        issueTask?.cancel()
    }

    public func start() {
        bootstrapTask?.cancel()
        bootstrapTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.bootstrap()
            self.startPlayerStatePolling()
        }
    }

    public func stop() {
        bootstrapTask?.cancel()
        pollTask?.cancel()
        lyricTask?.cancel()
        transitionSyncTask?.cancel()
        issueTask?.cancel()
        bootstrapTask = nil
        pollTask = nil
        lyricTask = nil
        transitionSyncTask = nil
        issueTask = nil
    }

    public func bootstrap() async {
        state.lyricClockNowMs = nowMilliseconds()
        state.desktopApps = (try? await localAgent.desktopSummary()) ?? []
        await ensureSnapshotReady(forceImport: false)
        await refreshLocalPlayerState()
        await refreshLyricsForCurrentTrack()
        syncLyricsTicker()
        if shouldCreateStationIssue(for: state.localPlayer.currentTrack, lyricsOnly: state.lyricsOnly) {
            await regenerateIssue()
        } else {
            clearStationIssueState()
        }
    }

    public func ensureSnapshotReady(forceImport: Bool) async {
        var status = (try? await localAgent.snapshotStatus()) ?? SnapshotMeta()
        if (forceImport || !status.ready) && !state.loading {
            state.snapshotMessage = "正在读取本地 Music XML..."
        }
        if forceImport || !status.ready {
            _ = try? await localAgent.importLibrary()
            status = (try? await localAgent.snapshotStatus()) ?? status
        }
        state.snapshotReady = status.ready
        state.snapshotMessage = status.ready
            ? "曲库画像 \(formatSnapshotTime(status.lastImportedAt))"
            : "等待 Music XML 曲库画像"
        state.libraryTracks = (try? await localAgent.libraryTracks(limit: 2_000)) ?? []
    }

    public func refreshLocalPlayerState(includeArtwork: Bool? = nil) async {
        let shouldIncludeArtwork = includeArtwork
            ?? ((state.localPlayer.currentTrack?.artworkDataUrl ?? "").isEmpty)
        let requestStartedAtMs = nowMilliseconds()
        let fetched = (try? await localAgent.playerState(includeArtwork: shouldIncludeArtwork)) ?? PlayerState(
            appRunning: false,
            playerState: "unknown",
            currentTrack: nil,
            positionMs: nil,
            automationAvailable: false,
            accessibilityAvailable: false
        )
        let requestFinishedAtMs = nowMilliseconds()
        let observedAtMs = requestStartedAtMs + (max(0, requestFinishedAtMs - requestStartedAtMs) / 2)

        var payload = fetched
        let fetchedTrackKey = stationIssueTrackKey(payload.currentTrack)
        let currentTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)

        // Seamless transition guard: ignore stale poll responses that still report the previous track
        // briefly after com.apple.Music.playerInfo already announced the incoming track.
        if !transitionTargetTrackKey.isEmpty,
           requestFinishedAtMs - pendingTransitionAtMs <= 3_000,
           !fetchedTrackKey.isEmpty,
           fetchedTrackKey == transitionPreviousTrackKey,
           fetchedTrackKey != transitionTargetTrackKey {
            return
        }

        // Preserve notified streaming track if AppleScript transiently returns empty current track (-1728)
        // during AutoMix / crossfade transitions.
        if payload.appRunning,
           payload.playerState == "playing",
           payload.currentTrack == nil,
           let notifiedTrack = lastNotifiedTrack,
           requestFinishedAtMs - lastNotifiedAtMs <= 10_000 {
            payload.currentTrack = notifiedTrack
        }

        let resolvedTrackKey = stationIssueTrackKey(payload.currentTrack)
        if !transitionTargetTrackKey.isEmpty && resolvedTrackKey == transitionTargetTrackKey {
            transitionPreviousTrackKey = ""
            transitionTargetTrackKey = ""
            pendingTransitionAtMs = 0
        }

        if let existingArtwork = state.localPlayer.currentTrack?.artworkDataUrl,
           !existingArtwork.isEmpty,
           resolvedTrackKey == currentTrackKey,
           (payload.currentTrack?.artworkDataUrl ?? "").isEmpty {
            payload.currentTrack?.artworkDataUrl = existingArtwork
        }

        let trackChanged = !resolvedTrackKey.isEmpty && resolvedTrackKey != lastObservedTrackKey
        if trackChanged {
            state.lyricOffsetMs = 0
            lastObservedTrackKey = resolvedTrackKey
        } else if resolvedTrackKey.isEmpty && payload.playerState == "stopped" {
            lastObservedTrackKey = ""
        }

        state.localPlayer = payload
        state.playerStateObservedAtMs = observedAtMs
        state.lyricClockNowMs = requestFinishedAtMs
        state.listeningSnapshot = buildListeningSnapshot(payload)
        if var context = state.contextSnapshot {
            context.listeningSnapshot = state.listeningSnapshot
            state.contextSnapshot = context
        }

        if !shouldIncludeArtwork,
           !resolvedTrackKey.isEmpty,
           (state.localPlayer.currentTrack?.artworkDataUrl ?? "").isEmpty {
            Task { [weak self] in
                await self?.refreshArtworkIfNeeded(forTrackKey: resolvedTrackKey)
            }
        }
    }

    public func handleSystemMusicNotification(_ notification: SystemMusicPlayerNotification) async {
        let nowMs = nowMilliseconds()
        if let notifiedTrack = notification.track {
            lastNotifiedTrack = notifiedTrack
            lastNotifiedAtMs = nowMs
        } else if notification.playerState == "stopped" {
            lastNotifiedTrack = nil
            lastNotifiedAtMs = nowMs
        }

        let previousTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
        let incomingTrack = notification.track
        let incomingTrackKey = stationIssueTrackKey(incomingTrack)
        let trackChanged = !incomingTrackKey.isEmpty && incomingTrackKey != previousTrackKey

        if trackChanged {
            transitionPreviousTrackKey = previousTrackKey
            transitionTargetTrackKey = incomingTrackKey
            pendingTransitionAtMs = nowMs
            lastObservedTrackKey = incomingTrackKey
            state.lyricOffsetMs = 0

            var nextPlayer = state.localPlayer
            nextPlayer.appRunning = true
            nextPlayer.playerState = notification.playerState
            nextPlayer.currentTrack = incomingTrack
            nextPlayer.positionMs = 0
            state.localPlayer = nextPlayer
            state.playerStateObservedAtMs = nowMs
            state.lyricClockNowMs = nowMs
            state.listeningSnapshot = buildListeningSnapshot(nextPlayer)
            if var context = state.contextSnapshot {
                context.listeningSnapshot = state.listeningSnapshot
                state.contextSnapshot = context
            }

            syncLyricsTicker()

            let shouldRegenerate = !state.lyricsOnly
                && incomingTrackKey != lastStationIssueTrackKey
                && incomingTrackKey != inFlightIssueTrackKey
            if shouldRegenerate {
                beginTrackBoundContentRefresh()
                scheduleIssueRegeneration()
            }

            await refreshLyricsForCurrentTrack()
            scheduleSeamlessTransitionCalibration(targetTrackKey: incomingTrackKey)
            return
        }

        var updatedPlayer = state.localPlayer
        updatedPlayer.appRunning = true
        updatedPlayer.playerState = notification.playerState
        if notification.playerState == "stopped" {
            updatedPlayer.currentTrack = nil
            updatedPlayer.positionMs = 0
        }
        state.localPlayer = updatedPlayer
        state.lyricClockNowMs = nowMs
        state.listeningSnapshot = buildListeningSnapshot(updatedPlayer)
        syncLyricsTicker()
        await refreshLocalPlayerState(includeArtwork: false)
    }

    public func pollPlayerStateOnce() async {
        let previousTrackKey = lastStationIssueTrackKey
        await refreshLocalPlayerState()
        let nextTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
        let shouldRegenerate = !state.lyricsOnly
            && !nextTrackKey.isEmpty
            && nextTrackKey != previousTrackKey
            && nextTrackKey != inFlightIssueTrackKey
        if shouldRegenerate {
            beginTrackBoundContentRefresh()
        }
        await refreshLyricsForCurrentTrack()
        syncLyricsTicker()
        if shouldRegenerate {
            await regenerateIssue()
        } else if nextTrackKey.isEmpty {
            clearStationIssueState()
        }
    }

    public func sendPlayerControl(_ action: PlayerControl) async {
        let requested = action == .previous
            ? resolvePreviousPlayerAction(
                positionMs: estimatePlaybackPosition(
                    positionMs: Double(state.localPlayer.positionMs ?? 0),
                    playerState: state.localPlayer.playerState,
                    observedAtMs: state.playerStateObservedAtMs,
                    nowMs: nowMilliseconds(),
                    durationMs: Double(state.localPlayer.currentTrack?.durationMs ?? 0)
                )
            )
            : action

        state.playerBusy = true
        state.playerMessage = "正在同步 Music..."
        let trackBeforeControl = stationIssueTrackKey(state.localPlayer.currentTrack)
        let previousIssueTrackKey = lastStationIssueTrackKey
        let wasLoading = state.loading
        let wasStreaming = state.commentStreaming
        let response = try? await localAgent.sendPlayerControl(requested)
        state.playerMessage = response?.message ?? "本地 Music 控制失败，请确认 Agent 正在运行。"
        state.playerBusy = false

        if requested == .previous || requested == .next {
            _ = await waitForTrackChange(after: trackBeforeControl)
        }
        await refreshLocalPlayerState()
        let nextTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
        let shouldRegenerate = !state.lyricsOnly
            && requested != .playpause
            && requested != .restart
            && shouldRegenerateStationIssue(
                previousTrackKey: previousIssueTrackKey,
                nextTrackKey: nextTrackKey,
                loading: wasLoading,
                streaming: wasStreaming
            )
        if shouldRegenerate {
            beginTrackBoundContentRefresh()
        }
        await refreshLyricsForCurrentTrack()
        syncLyricsTicker()

        if requested == .playpause || requested == .restart {
            return
        }

        if shouldRegenerate {
            await regenerateIssue()
        } else if nextTrackKey.isEmpty {
            clearStationIssueState()
        }
    }

    public func regenerateIssue() async {
        guard shouldCreateStationIssue(for: state.localPlayer.currentTrack, lyricsOnly: state.lyricsOnly) else {
            clearStationIssueState()
            return
        }

        let targetTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
        issueRequestGeneration += 1
        let generation = issueRequestGeneration
        inFlightIssueTrackKey = targetTrackKey
        defer {
            if generation == issueRequestGeneration {
                inFlightIssueTrackKey = ""
            }
        }

        state.loading = true
        state.commentStreaming = false

        let fallbackContext = createFallbackContext()
        let request = ContextResolveRequest(
            desktopSummary: state.desktopApps,
            calendarLoad: inferCalendarLoad(desktopApps: state.desktopApps),
            listeningSnapshot: state.listeningSnapshot
        )
        let context = (try? await core.resolveContext(request)) ?? fallbackContext
        guard generation == issueRequestGeneration,
              stationIssueTrackKey(state.localPlayer.currentTrack) == targetTrackKey else {
            return
        }
        state.contextSnapshot = context

        let fallbackSession = createFallbackSession(context: context)
        let session = (try? await core.createRadioSession(context: context)) ?? fallbackSession
        guard generation == issueRequestGeneration,
              stationIssueTrackKey(state.localPlayer.currentTrack) == targetTrackKey else {
            return
        }
        state.sessionId = session.sessionId.isEmpty ? "demo-session" : session.sessionId
        state.stationIssue = session.stationIssue
        lastStationIssueTrackKey = targetTrackKey
        state.loading = false
        await streamDJComment(generation: generation, targetTrackKey: targetTrackKey)
    }

    public func streamDJComment(generation: Int? = nil, targetTrackKey: String? = nil) async {
        guard !state.sessionId.isEmpty, !state.lyricsOnly else {
            return
        }
        let expectedGeneration = generation ?? issueRequestGeneration
        let expectedTrackKey = targetTrackKey ?? stationIssueTrackKey(state.localPlayer.currentTrack)
        let existingText = state.stationIssue?.recommendationText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard existingText.isEmpty else {
            state.commentStreaming = false
            return
        }

        state.commentStreaming = true
        state.stationIssue = mergeStationIssueText(state.stationIssue, text: "")
        var text = ""

        for await event in core.streamDJComment(sessionId: state.sessionId) {
            guard expectedGeneration == issueRequestGeneration,
                  stationIssueTrackKey(state.localPlayer.currentTrack) == expectedTrackKey else {
                return
            }
            switch event {
            case .delta(let delta):
                text += delta
            case .done(let finalText):
                text = finalText.isEmpty ? text : finalText
            }
            state.stationIssue = mergeStationIssueText(state.stationIssue, text: text)
        }

        guard expectedGeneration == issueRequestGeneration else {
            return
        }
        state.commentStreaming = false
    }

    public func setLyricsOnlyMode(_ lyricsOnly: Bool) {
        state.lyricsOnly = lyricsOnly
        if lyricsOnly {
            state.loading = false
            state.commentStreaming = false
        }
        onWindowModeChange?(lyricsOnly ? WidgetWindowBridge.lyricsOnlyModeName : WidgetWindowBridge.fullModeName)
        syncLyricsTicker()
    }

    public func toggleLyricsOnlyMode() {
        setLyricsOnlyMode(!state.lyricsOnly)
    }

    public func nudgeLyrics(by deltaMilliseconds: Int) {
        state.lyricOffsetMs += Double(deltaMilliseconds)
        state.lyricClockNowMs = nowMilliseconds()
    }

    public func openLyricsSearch() {
        if state.lyricsOnly {
            setLyricsOnlyMode(false)
        }
        let track = state.localPlayer.currentTrack
        state.lyricsSearchOpen = true
        state.lyricsSearchTitle = track?.title ?? state.lyricsSearchTitle
        state.lyricsSearchArtist = track?.artist ?? state.lyricsSearchArtist
        state.lyricsSearchStatus = "idle"
        state.lyricsSearchResults = []
        state.lyricsSearchMessage = ""
    }

    public func closeLyricsSearch() {
        state.lyricsSearchOpen = false
        state.lyricsSearchMessage = ""
    }

    public func updateLyricsSearchTitle(_ title: String) {
        state.lyricsSearchTitle = title
    }

    public func updateLyricsSearchArtist(_ artist: String) {
        state.lyricsSearchArtist = artist
    }

    public func searchLyricsCandidates() async {
        let title = state.lyricsSearchTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = state.lyricsSearchArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !artist.isEmpty else {
            state.lyricsSearchMessage = "请输入歌曲标题或歌手"
            return
        }

        state.lyricsSearchStatus = "loading"
        state.lyricsSearchResults = []
        state.lyricsSearchMessage = ""

        let durationSeconds = state.localPlayer.currentTrack?.durationMs.map { Int((Double($0) / 1_000).rounded()) }
        let response = (try? await localAgent.searchLyrics(title: title, artist: artist, durationSeconds: durationSeconds, limit: 8))
            ?? LyricsSearchResponse(status: "error", candidates: [], message: "歌词搜索暂时不可用")
        state.lyricsSearchStatus = response.status
        state.lyricsSearchResults = response.candidates
        state.lyricsSearchMessage = response.message.isEmpty
            ? (response.candidates.isEmpty ? "没有匹配到同步歌词" : "")
            : response.message
    }

    public func applyLyricsCandidate(at index: Int) async {
        guard state.lyricsSearchResults.indices.contains(index),
              let currentTrack = state.localPlayer.currentTrack,
              !lyricsTrackKey(currentTrack).isEmpty else {
            return
        }
        let candidate = state.lyricsSearchResults[index]
        guard !candidate.lines.isEmpty else {
            return
        }

        state.lyricsSearchStatus = "loading"
        do {
            _ = try await localAgent.cacheLyrics(candidate, for: currentTrack)
        } catch {
            state.lyricsSearchStatus = "error"
            state.lyricsSearchMessage = "保存歌词失败，请重试"
            return
        }
        guard lyricsTrackKey(state.localPlayer.currentTrack) == lyricsTrackKey(currentTrack) else {
            return
        }
        state.lyrics = LyricsResponse(
            trackKey: lyricsTrackKey(currentTrack),
            status: "ok",
            source: candidate.source.isEmpty ? "manual" : candidate.source,
            searchMode: candidate.searchMode.isEmpty ? "manual" : candidate.searchMode,
            track: candidate.track,
            lines: candidate.lines,
            message: ""
        )
        state.lyricsSearchOpen = false
        state.lyricsSearchStatus = "idle"
        state.lyricsSearchMessage = ""
    }

    public func markCurrentTrackAsLastIssueTrack() {
        lastStationIssueTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
    }

    public func miniRecommendations() -> MiniRecommendations {
        buildMiniRecommendations(stationIssue: state.stationIssue)
    }

    public func currentPlaybackTiming() -> (positionMs: Double, durationMs: Double, percent: Double) {
        let durationMs = Double(state.localPlayer.currentTrack?.durationMs ?? 0)
        let positionMs = estimatePlaybackPosition(
            positionMs: Double(state.localPlayer.positionMs ?? 0),
            playerState: state.localPlayer.playerState,
            observedAtMs: state.playerStateObservedAtMs,
            nowMs: state.lyricClockNowMs == 0 ? nowMilliseconds() : state.lyricClockNowMs,
            durationMs: durationMs
        )
        let progress = buildPlaybackProgress(positionMs: positionMs, durationMs: durationMs)
        return (positionMs: positionMs, durationMs: durationMs, percent: progress.percent)
    }

    public func currentVisibleLyrics() -> [VisibleLyricLine] {
        if state.lyrics.searchMode == "plain" {
            return staticLyrics(lines: state.lyrics.lines)
        }
        let position = estimateLyricPosition(
            positionMs: Double(state.localPlayer.positionMs ?? 0),
            offsetMs: state.lyricOffsetMs,
            playerState: state.localPlayer.playerState,
            observedAtMs: state.playerStateObservedAtMs,
            nowMs: state.lyricClockNowMs == 0 ? nowMilliseconds() : state.lyricClockNowMs,
            durationMs: Double(state.localPlayer.currentTrack?.durationMs ?? 0)
        )
        return visibleLyrics(lines: state.lyrics.lines, positionMs: position)
    }

    private func startPlayerStatePolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await self?.pollPlayerStateOnce()
            }
        }
    }

    private func scheduleSeamlessTransitionCalibration(targetTrackKey: String) {
        transitionSyncTask?.cancel()
        transitionSyncTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshLocalPlayerState(includeArtwork: true)
            if Task.isCancelled { return }

            // During crossfade / AutoMix, AppleScript may still report the previous track or a
            // transitional position right when the notification fires. Follow up shortly to lock
            // onto the exact incoming playback position and artwork.
            try? await Task.sleep(nanoseconds: 450_000_000)
            if Task.isCancelled { return }
            guard stationIssueTrackKey(self.state.localPlayer.currentTrack) == targetTrackKey else { return }
            let needsArtwork = (self.state.localPlayer.currentTrack?.artworkDataUrl ?? "").isEmpty
            await self.refreshLocalPlayerState(includeArtwork: needsArtwork)
        }
    }

    private func scheduleIssueRegeneration() {
        issueTask?.cancel()
        issueTask = Task { [weak self] in
            await self?.regenerateIssue()
        }
    }

    private func refreshArtworkIfNeeded(forTrackKey targetTrackKey: String) async {
        guard let fetched = try? await localAgent.playerState(includeArtwork: true),
              stationIssueTrackKey(fetched.currentTrack) == targetTrackKey,
              stationIssueTrackKey(state.localPlayer.currentTrack) == targetTrackKey,
              let artwork = fetched.currentTrack?.artworkDataUrl,
              !artwork.isEmpty else {
            return
        }
        state.localPlayer.currentTrack?.artworkDataUrl = artwork
        state.listeningSnapshot = buildListeningSnapshot(state.localPlayer)
    }

    private func syncLyricsTicker() {
        let shouldTick = state.localPlayer.playerState == "playing"
        if shouldTick && lyricTask == nil {
            lyricTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    await MainActor.run {
                        guard let self else {
                            return
                        }
                        if self.state.localPlayer.playerState != "playing" {
                            self.syncLyricsTicker()
                            return
                        }
                        self.state.lyricClockNowMs = self.nowMilliseconds()
                    }
                }
            }
        } else if !shouldTick {
            lyricTask?.cancel()
            lyricTask = nil
        }
    }

    private func refreshLyricsForCurrentTrack() async {
        let track = state.localPlayer.currentTrack
        let trackKey = lyricsTrackKey(track)
        guard let track, !trackKey.isEmpty else {
            lyricsRequestGeneration += 1
            state.lyrics = LyricsResponse(trackKey: "", status: "idle", source: "", searchMode: "", track: nil, lines: [], message: "等待当前歌曲歌词")
            return
        }
        if state.lyrics.trackKey == trackKey && state.lyrics.status != "loading" {
            return
        }

        lyricsRequestGeneration += 1
        let generation = lyricsRequestGeneration
        state.lyrics = LyricsResponse(trackKey: trackKey, status: "loading", source: "", searchMode: "", track: nil, lines: [], message: "正在加载歌词...")
        let response = (try? await localAgent.lyrics(for: track)) ?? LyricsResponse.noLyrics(message: "歌词暂时不可用")
        guard generation == lyricsRequestGeneration,
              lyricsTrackKey(state.localPlayer.currentTrack) == trackKey else {
            return
        }
        state.lyrics = LyricsResponse(
            trackKey: trackKey,
            status: response.status,
            source: response.source,
            searchMode: response.searchMode,
            track: response.track,
            lines: response.lines,
            message: response.message.isEmpty ? (response.status == "ok" ? "" : "没有找到同步歌词") : response.message
        )
    }

    private func waitForTrackChange(after previousTrackKey: String) async -> String {
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            await refreshLocalPlayerState()
            let nextTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
            if !nextTrackKey.isEmpty && nextTrackKey != previousTrackKey {
                return nextTrackKey
            }
        }
        return stationIssueTrackKey(state.localPlayer.currentTrack)
    }

    private func createFallbackContext() -> ContextSnapshot {
        ContextSnapshot(
            sceneLabels: ["此刻电台"],
            moodHints: ["平稳推进"],
            calendarLoad: inferCalendarLoad(desktopApps: state.desktopApps),
            desktopSummary: state.desktopApps,
            tasteAnchors: ["电子氛围", "稳定律动"],
            recentMeeting: MeetingSummary(),
            listeningSnapshot: state.listeningSnapshot
        )
    }

    private func createFallbackSession(context: ContextSnapshot) -> RadioSessionResponse {
        RadioSessionResponse(
            sessionId: "demo-session",
            conversationId: "demo-conversation",
            currentScene: context.sceneLabels,
            stationIssue: StationIssue.nativeFallback(recommendationText: "我会分析当前歌曲的演唱技巧与情感、歌词大意，并核实它是否来源于动漫或电视剧。")
        )
    }

    private func clearStationIssueState() {
        issueRequestGeneration += 1
        inFlightIssueTrackKey = ""
        state.loading = false
        state.commentStreaming = false
        state.stationIssue = nil
        state.sessionId = ""
        lastStationIssueTrackKey = stationIssueTrackKey(state.localPlayer.currentTrack)
    }

    private func beginTrackBoundContentRefresh() {
        state.loading = true
        state.commentStreaming = false
        state.stationIssue = nil
        state.sessionId = ""
    }

    private func formatSnapshotTime(_ value: String) -> String {
        guard !value.isEmpty else {
            return "待同步"
        }
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: value) else {
            return value
        }
        let output = DateFormatter()
        output.locale = Locale(identifier: "zh_CN")
        output.dateFormat = "MM/dd HH:mm"
        return output.string(from: date)
    }
}
