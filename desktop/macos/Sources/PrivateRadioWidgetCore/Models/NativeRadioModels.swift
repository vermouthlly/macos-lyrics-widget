import Foundation

public struct Track: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var persistentId: String?
    public var durationMs: Int?
    public var artworkDataUrl: String?

    public init(
        title: String = "",
        artist: String = "",
        album: String = "",
        persistentId: String? = nil,
        durationMs: Int? = nil,
        artworkDataUrl: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.persistentId = persistentId
        self.durationMs = durationMs
        self.artworkDataUrl = artworkDataUrl
    }
}

public struct PlayerState: Codable, Equatable, Sendable {
    public var appRunning: Bool
    public var playerState: String
    public var currentTrack: Track?
    public var positionMs: Int?
    public var lastResolution: PlayerControlResponse?
    public var automationAvailable: Bool
    public var accessibilityAvailable: Bool

    public init(
        appRunning: Bool = false,
        playerState: String = "stopped",
        currentTrack: Track? = nil,
        positionMs: Int? = nil,
        lastResolution: PlayerControlResponse? = nil,
        automationAvailable: Bool = true,
        accessibilityAvailable: Bool = false
    ) {
        self.appRunning = appRunning
        self.playerState = playerState
        self.currentTrack = currentTrack
        self.positionMs = positionMs
        self.lastResolution = lastResolution
        self.automationAvailable = automationAvailable
        self.accessibilityAvailable = accessibilityAvailable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.appRunning = try container.decodeIfPresent(Bool.self, forKey: .appRunning) ?? false
        self.playerState = try container.decodeIfPresent(String.self, forKey: .playerState) ?? "stopped"
        self.currentTrack = try container.decodeIfPresent(Track.self, forKey: .currentTrack)
        self.positionMs = try container.decodeIfPresent(Int.self, forKey: .positionMs)
        self.lastResolution = try container.decodeIfPresent(PlayerControlResponse.self, forKey: .lastResolution)
        self.automationAvailable = try container.decodeIfPresent(Bool.self, forKey: .automationAvailable) ?? true
        self.accessibilityAvailable = try container.decodeIfPresent(Bool.self, forKey: .accessibilityAvailable) ?? false
    }
}

public enum PlayerControl: String, Codable, CaseIterable, Sendable {
    case previous = "previous_track"
    case restart = "restart_track"
    case playpause
    case next = "next_track"

    public var endpointPath: String {
        switch self {
        case .previous:
            return "/v1/local/player/previous"
        case .restart:
            return "/v1/local/player/restart"
        case .playpause:
            return "/v1/local/player/playpause"
        case .next:
            return "/v1/local/player/next"
        }
    }
}

public struct PlayerControlResponse: Codable, Equatable, Sendable {
    public var status: String
    public var resolution: String?
    public var resolvedTrack: Track?
    public var searchQuery: String?
    public var message: String

    public init(
        status: String = "ok",
        resolution: String? = nil,
        resolvedTrack: Track? = nil,
        searchQuery: String? = nil,
        message: String = ""
    ) {
        self.status = status
        self.resolution = resolution
        self.resolvedTrack = resolvedTrack
        self.searchQuery = searchQuery
        self.message = message
    }
}

public struct DesktopAppSummary: Codable, Equatable, Sendable {
    public var appName: String
    public var bundleId: String?
    public var dwellSeconds: Int
    public var frontmost: Bool?
    public var cpuPercent: Double?
    public var memoryBytes: Int64?
    public var activityScore: Double?

    public init(
        appName: String = "",
        bundleId: String? = nil,
        dwellSeconds: Int = 0,
        frontmost: Bool? = nil,
        cpuPercent: Double? = nil,
        memoryBytes: Int64? = nil,
        activityScore: Double? = nil
    ) {
        self.appName = appName
        self.bundleId = bundleId
        self.dwellSeconds = dwellSeconds
        self.frontmost = frontmost
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.activityScore = activityScore
    }
}

public struct SnapshotMeta: Codable, Equatable, Sendable {
    public var ready: Bool
    public var version: Int
    public var generatedAt: String
    public var lastImportedAt: String
    public var librarySongCount: Int
    public var playlistCount: Int

    public init(
        ready: Bool = false,
        version: Int = 0,
        generatedAt: String = "",
        lastImportedAt: String = "",
        librarySongCount: Int = 0,
        playlistCount: Int = 0
    ) {
        self.ready = ready
        self.version = version
        self.generatedAt = generatedAt
        self.lastImportedAt = lastImportedAt
        self.librarySongCount = librarySongCount
        self.playlistCount = playlistCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ready = try container.decodeIfPresent(Bool.self, forKey: .ready) ?? false
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0
        self.generatedAt = try container.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
        self.lastImportedAt = try container.decodeIfPresent(String.self, forKey: .lastImportedAt) ?? ""
        self.librarySongCount = try container.decodeIfPresent(Int.self, forKey: .librarySongCount) ?? 0
        self.playlistCount = try container.decodeIfPresent(Int.self, forKey: .playlistCount) ?? 0
    }
}

public struct ImportLibraryResult: Codable, Equatable, Sendable {
    public var status: String
    public var trackCount: Int
    public var playlistCount: Int
    public var lastImportedAt: String
    public var librarySongCount: Int

    public init(status: String = "", trackCount: Int = 0, playlistCount: Int = 0, lastImportedAt: String = "", librarySongCount: Int = 0) {
        self.status = status
        self.trackCount = trackCount
        self.playlistCount = playlistCount
        self.lastImportedAt = lastImportedAt
        self.librarySongCount = librarySongCount
    }
}

public struct LibraryTrack: Codable, Equatable, Sendable {
    public var trackId: Int
    public var title: String
    public var artist: String
    public var album: String
    public var genre: String
    public var durationMs: Int
    public var persistentId: String?
    public var appleMusic: Bool
    public var kind: String?
    public var tags: [String]

    public init(
        trackId: Int = 0,
        title: String = "",
        artist: String = "",
        album: String = "",
        genre: String = "",
        durationMs: Int = 0,
        persistentId: String? = nil,
        appleMusic: Bool = false,
        kind: String? = nil,
        tags: [String] = []
    ) {
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.durationMs = durationMs
        self.persistentId = persistentId
        self.appleMusic = appleMusic
        self.kind = kind
        self.tags = tags
    }
}

public struct LyricLine: Codable, Equatable, Sendable {
    public var timeMs: Int
    public var text: String

    public init(timeMs: Int, text: String) {
        self.timeMs = timeMs
        self.text = text
    }
}

public struct VisibleLyricLine: Equatable, Sendable {
    public var timeMs: Int?
    public var text: String
    public var isActive: Bool
    public var isPlaceholder: Bool

    public init(timeMs: Int? = nil, text: String = "", isActive: Bool = false, isPlaceholder: Bool = false) {
        self.timeMs = timeMs
        self.text = text
        self.isActive = isActive
        self.isPlaceholder = isPlaceholder
    }
}

public struct LyricsTrack: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String

    public init(title: String = "", artist: String = "", album: String = "") {
        self.title = title
        self.artist = artist
        self.album = album
    }
}

public struct LyricsResponse: Codable, Equatable, Sendable {
    public var trackKey: String
    public var status: String
    public var source: String
    public var searchMode: String
    public var track: LyricsTrack?
    public var lines: [LyricLine]
    public var message: String

    public init(trackKey: String = "", status: String = "idle", source: String = "", searchMode: String = "", track: LyricsTrack? = nil, lines: [LyricLine] = [], message: String = "") {
        self.trackKey = trackKey
        self.status = status
        self.source = source
        self.searchMode = searchMode
        self.track = track
        self.lines = lines
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.trackKey = try container.decodeIfPresent(String.self, forKey: .trackKey) ?? ""
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "no_lyrics"
        self.source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.searchMode = try container.decodeIfPresent(String.self, forKey: .searchMode) ?? ""
        self.track = try container.decodeIfPresent(LyricsTrack.self, forKey: .track)
        self.lines = try container.decodeIfPresent([LyricLine].self, forKey: .lines) ?? []
        self.message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
    }

    public static func noLyrics(message: String) -> LyricsResponse {
        LyricsResponse(trackKey: "", status: "no_lyrics", source: "", searchMode: "", track: nil, lines: [], message: message)
    }
}

public struct LyricsCandidate: Codable, Equatable, Sendable {
    public var id: String
    public var source: String
    public var searchMode: String
    public var track: LyricsTrack
    public var lines: [LyricLine]

    public init(id: String = "", source: String = "", searchMode: String = "", track: LyricsTrack = LyricsTrack(), lines: [LyricLine] = []) {
        self.id = id
        self.source = source
        self.searchMode = searchMode
        self.track = track
        self.lines = lines
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case source
        case provider
        case searchMode
        case track
        case lines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.source = try container.decodeIfPresent(String.self, forKey: .source)
            ?? container.decodeIfPresent(String.self, forKey: .provider)
            ?? ""
        self.searchMode = try container.decodeIfPresent(String.self, forKey: .searchMode) ?? ""
        self.track = try container.decodeIfPresent(LyricsTrack.self, forKey: .track) ?? LyricsTrack()
        self.lines = try container.decodeIfPresent([LyricLine].self, forKey: .lines) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(source, forKey: .source)
        try container.encode(searchMode, forKey: .searchMode)
        try container.encode(track, forKey: .track)
        try container.encode(lines, forKey: .lines)
    }
}

public struct LyricsSearchResponse: Codable, Equatable, Sendable {
    public var status: String
    public var candidates: [LyricsCandidate]
    public var message: String

    public init(status: String = "idle", candidates: [LyricsCandidate] = [], message: String = "") {
        self.status = status
        self.candidates = candidates
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "no_lyrics"
        self.candidates = try container.decodeIfPresent([LyricsCandidate].self, forKey: .candidates) ?? []
        self.message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
    }
}

public struct ListeningSnapshot: Codable, Equatable, Sendable {
    public var appRunning: Bool
    public var isPlaying: Bool
    public var playerState: String
    public var summary: String
    public var detail: String
    public var title: String?
    public var artist: String?
    public var album: String?
    public var currentTrack: Track?

    public init(
        appRunning: Bool = false,
        isPlaying: Bool = false,
        playerState: String = "stopped",
        summary: String = "当前未播放",
        detail: String = "等待 Music 同步当前歌曲",
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        currentTrack: Track? = nil
    ) {
        self.appRunning = appRunning
        self.isPlaying = isPlaying
        self.playerState = playerState
        self.summary = summary
        self.detail = detail
        self.title = title
        self.artist = artist
        self.album = album
        self.currentTrack = currentTrack
    }
}

public struct MeetingSummary: Codable, Equatable, Sendable {
    public var title: String
    public var relativeTime: String
    public var source: String

    public init(title: String = "", relativeTime: String = "", source: String = "local") {
        self.title = title
        self.relativeTime = relativeTime
        self.source = source
    }
}

public struct ContextResolveRequest: Codable, Equatable, Sendable {
    public var desktopSummary: [DesktopAppSummary]
    public var calendarLoad: String
    public var listeningSnapshot: ListeningSnapshot

    public init(desktopSummary: [DesktopAppSummary], calendarLoad: String, listeningSnapshot: ListeningSnapshot) {
        self.desktopSummary = desktopSummary
        self.calendarLoad = calendarLoad
        self.listeningSnapshot = listeningSnapshot
    }
}

public struct ContextSnapshot: Codable, Equatable, Sendable {
    public var sceneLabels: [String]
    public var moodHints: [String]
    public var calendarLoad: String
    public var desktopSummary: [DesktopAppSummary]
    public var tasteAnchors: [String]
    public var recentMeeting: MeetingSummary
    public var listeningSnapshot: ListeningSnapshot

    public init(
        sceneLabels: [String] = [],
        moodHints: [String] = [],
        calendarLoad: String = "",
        desktopSummary: [DesktopAppSummary] = [],
        tasteAnchors: [String] = [],
        recentMeeting: MeetingSummary = MeetingSummary(),
        listeningSnapshot: ListeningSnapshot = ListeningSnapshot()
    ) {
        self.sceneLabels = sceneLabels
        self.moodHints = moodHints
        self.calendarLoad = calendarLoad
        self.desktopSummary = desktopSummary
        self.tasteAnchors = tasteAnchors
        self.recentMeeting = recentMeeting
        self.listeningSnapshot = listeningSnapshot
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sceneLabels = try container.decodeIfPresent([String].self, forKey: .sceneLabels) ?? []
        self.moodHints = try container.decodeIfPresent([String].self, forKey: .moodHints) ?? []
        self.calendarLoad = try container.decodeIfPresent(String.self, forKey: .calendarLoad) ?? ""
        self.desktopSummary = try container.decodeIfPresent([DesktopAppSummary].self, forKey: .desktopSummary) ?? []
        self.tasteAnchors = try container.decodeIfPresent([String].self, forKey: .tasteAnchors) ?? []
        self.recentMeeting = try container.decodeIfPresent(MeetingSummary.self, forKey: .recentMeeting) ?? MeetingSummary()
        self.listeningSnapshot = try container.decodeIfPresent(ListeningSnapshot.self, forKey: .listeningSnapshot) ?? ListeningSnapshot()
    }
}

public struct RadioSessionResponse: Codable, Equatable, Sendable {
    public var sessionId: String
    public var conversationId: String
    public var currentScene: [String]
    public var stationIssue: StationIssue

    public init(sessionId: String = "", conversationId: String = "", currentScene: [String] = [], stationIssue: StationIssue = StationIssue.nativeFallback()) {
        self.sessionId = sessionId
        self.conversationId = conversationId
        self.currentScene = currentScene
        self.stationIssue = stationIssue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.conversationId = try container.decodeIfPresent(String.self, forKey: .conversationId) ?? ""
        self.currentScene = try container.decodeIfPresent([String].self, forKey: .currentScene) ?? []
        self.stationIssue = try container.decodeIfPresent(StationIssue.self, forKey: .stationIssue) ?? StationIssue.nativeFallback()
    }
}

public struct SongPortrait: Codable, Equatable, Sendable {
    public var accent: String
    public var headline: String
    public var observations: [SongPortraitObservation]
    public var artist: SongPortraitArtist

    public init(
        accent: String = "近",
        headline: String = "",
        observations: [SongPortraitObservation] = [],
        artist: SongPortraitArtist = SongPortraitArtist()
    ) {
        self.accent = accent
        self.headline = headline
        self.observations = observations
        self.artist = artist
    }
}

public struct SongPortraitObservation: Codable, Equatable, Sendable {
    public var label: String
    public var text: String

    public init(label: String = "", text: String = "") {
        self.label = label
        self.text = text
    }
}

public struct SongPortraitArtist: Codable, Equatable, Sendable {
    public var name: String
    public var insight: String

    public init(name: String = "", insight: String = "") {
        self.name = name
        self.insight = insight
    }
}

public struct StationIssue: Codable, Equatable, Sendable {
    public var title: String
    public var dek: String
    public var heroArtwork: String
    public var editorNote: String
    public var recommendationText: String
    public var sections: [RecommendationSection]
    public var songPortrait: SongPortrait

    public init(
        title: String = "",
        dek: String = "",
        heroArtwork: String = "",
        editorNote: String = "",
        recommendationText: String = "",
        sections: [RecommendationSection] = [],
        songPortrait: SongPortrait = SongPortrait()
    ) {
        self.title = title
        self.dek = dek
        self.heroArtwork = heroArtwork
        self.editorNote = editorNote
        self.recommendationText = recommendationText
        self.sections = sections
        self.songPortrait = songPortrait
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.dek = try container.decodeIfPresent(String.self, forKey: .dek) ?? ""
        self.heroArtwork = try container.decodeIfPresent(String.self, forKey: .heroArtwork) ?? ""
        self.editorNote = try container.decodeIfPresent(String.self, forKey: .editorNote) ?? ""
        self.recommendationText = try container.decodeIfPresent(String.self, forKey: .recommendationText) ?? ""
        self.sections = try container.decodeIfPresent([RecommendationSection].self, forKey: .sections) ?? []
        self.songPortrait = try container.decodeIfPresent(SongPortrait.self, forKey: .songPortrait)
            ?? fallbackSongPortrait(recommendationText: self.recommendationText, artist: "")
    }

    public static func nativeFallback(recommendationText: String = "我会分析当前歌曲的演唱技巧与情感、歌词大意，并核实它是否来源于动漫或电视剧。") -> StationIssue {
        StationIssue(
            title: "私人音乐电台",
            dek: "",
            heroArtwork: "",
            editorNote: recommendationText,
            recommendationText: recommendationText,
            sections: [
                RecommendationSection(
                    title: "",
                    tone: "",
                    songs: [
                        RecommendationSong(id: "fallback-song", title: "等待推荐", artist: "私人音乐电台", album: "", artwork: defaultArtworkURL, reason: "", sourceType: "fallback")
                    ]
                )
            ],
            songPortrait: fallbackSongPortrait(recommendationText: recommendationText, artist: "")
        )
    }
}

public struct RecommendationSection: Codable, Equatable, Sendable {
    public var title: String
    public var tone: String
    public var songs: [RecommendationSong]

    public init(title: String = "", tone: String = "", songs: [RecommendationSong] = []) {
        self.title = title
        self.tone = tone
        self.songs = songs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.tone = try container.decodeIfPresent(String.self, forKey: .tone) ?? ""
        self.songs = try container.decodeIfPresent([RecommendationSong].self, forKey: .songs) ?? []
    }
}

public struct RecommendationSong: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var artwork: String
    public var reason: String
    public var sourceType: String

    public init(id: String = "", title: String = "", artist: String = "", album: String = "", artwork: String = defaultArtworkURL, reason: String = "", sourceType: String = "") {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
        self.reason = reason
        self.sourceType = sourceType
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
        self.album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.artwork = try container.decodeIfPresent(String.self, forKey: .artwork) ?? defaultArtworkURL
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        self.sourceType = try container.decodeIfPresent(String.self, forKey: .sourceType) ?? ""
    }
}

public struct MiniRecommendations: Equatable, Sendable {
    public var recommendationText: String
    public var primarySong: RecommendationSong
    public var songPortrait: SongPortrait

    public init(recommendationText: String, primarySong: RecommendationSong, songPortrait: SongPortrait = SongPortrait()) {
        self.recommendationText = recommendationText
        self.primarySong = primarySong
        self.songPortrait = songPortrait
    }
}

public struct PlaybackProgress: Equatable, Sendable {
    public var percent: Double

    public init(percent: Double) {
        self.percent = percent
    }
}

public enum DJCommentStreamEvent: Equatable, Sendable {
    case delta(String)
    case done(String)
}

public struct SystemMusicPlayerNotification: Equatable, Sendable {
    public var playerState: String
    public var title: String
    public var artist: String
    public var album: String
    public var durationMs: Int?
    public var persistentId: String?

    public init(
        playerState: String,
        title: String = "",
        artist: String = "",
        album: String = "",
        durationMs: Int? = nil,
        persistentId: String? = nil
    ) {
        self.playerState = playerState
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.persistentId = persistentId
    }

    public var track: Track? {
        guard !title.isEmpty || !artist.isEmpty || !(persistentId ?? "").isEmpty else {
            return nil
        }
        return Track(
            title: title,
            artist: artist,
            album: album,
            persistentId: persistentId,
            durationMs: durationMs,
            artworkDataUrl: nil
        )
    }

    public static func parse(userInfo: [AnyHashable: Any]?) -> SystemMusicPlayerNotification? {
        guard let userInfo else {
            return nil
        }
        let rawState = (userInfo["Player State"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedState: String
        switch rawState {
        case "playing":
            normalizedState = "playing"
        case "paused":
            normalizedState = "paused"
        case "stopped":
            normalizedState = "stopped"
        default:
            return nil
        }

        let title = (userInfo["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (userInfo["Artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (userInfo["Album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let durationMs: Int?
        if let number = userInfo["Total Time"] as? NSNumber {
            let value = number.intValue
            durationMs = value > 0 ? value : nil
        } else if let rawDuration = userInfo["Total Time"] as? String, let parsed = Double(rawDuration), parsed > 0 {
            durationMs = Int(parsed.rounded())
        } else {
            durationMs = nil
        }

        let persistentId: String?
        if let pidString = userInfo["PersistentID"] as? String, !pidString.isEmpty {
            persistentId = pidString
        } else if let pidNumber = userInfo["PersistentID"] as? NSNumber {
            persistentId = String(format: "%016llX", pidNumber.uint64Value)
        } else {
            persistentId = nil
        }

        return SystemMusicPlayerNotification(
            playerState: normalizedState,
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            persistentId: persistentId
        )
    }
}

public let defaultArtworkURL = "https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?auto=format&fit=crop&w=1200&q=80"
