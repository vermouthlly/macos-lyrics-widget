import Foundation

public protocol LocalAgentClientProtocol: Sendable {
    func desktopSummary() async throws -> [DesktopAppSummary]
    func snapshotStatus() async throws -> SnapshotMeta
    func importLibrary() async throws -> ImportLibraryResult
    func libraryTracks(limit: Int) async throws -> [LibraryTrack]
    func playerState() async throws -> PlayerState
    func playerState(includeArtwork: Bool) async throws -> PlayerState
    func sendPlayerControl(_ control: PlayerControl) async throws -> PlayerControlResponse
    func lyrics(for track: Track) async throws -> LyricsResponse
    func searchLyrics(title: String, artist: String, durationSeconds: Int?, limit: Int) async throws -> LyricsSearchResponse
    func cacheLyrics(_ candidate: LyricsCandidate, for track: Track) async throws -> LyricsResponse
}

public extension LocalAgentClientProtocol {
    func playerState(includeArtwork: Bool) async throws -> PlayerState {
        try await playerState()
    }
}

public protocol CoreClientProtocol: Sendable {
    func resolveContext(_ request: ContextResolveRequest) async throws -> ContextSnapshot
    func createRadioSession(context: ContextSnapshot) async throws -> RadioSessionResponse
    func streamDJComment(sessionId: String) -> AsyncStream<DJCommentStreamEvent>
}

public final class URLSessionRadioClient: LocalAgentClientProtocol, CoreClientProtocol, @unchecked Sendable {
    private let localBaseURL: URL
    private let coreBaseURL: URL
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(
        localBaseURL: URL = URL(string: "http://127.0.0.1:8787")!,
        coreBaseURL: URL = URL(string: "http://127.0.0.1:8080")!,
        session: URLSession = .shared
    ) {
        self.localBaseURL = localBaseURL
        self.coreBaseURL = coreBaseURL
        self.session = session
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    public func desktopSummary() async throws -> [DesktopAppSummary] {
        let response: ItemsResponse<DesktopAppSummary> = try await get("/v1/local/desktop-summary", baseURL: localBaseURL)
        return response.items
    }

    public func snapshotStatus() async throws -> SnapshotMeta {
        try await get("/v1/local/snapshot-status", baseURL: localBaseURL)
    }

    public func importLibrary() async throws -> ImportLibraryResult {
        try await post("/v1/local/import-library", baseURL: localBaseURL, body: EmptyBody())
    }

    public func libraryTracks(limit: Int) async throws -> [LibraryTrack] {
        let response: ItemsResponse<LibraryTrack> = try await get("/v1/local/library-tracks?limit=\(max(1, limit))", baseURL: localBaseURL)
        return response.items
    }

    public func playerState() async throws -> PlayerState {
        try await playerState(includeArtwork: true)
    }

    public func playerState(includeArtwork: Bool) async throws -> PlayerState {
        if includeArtwork {
            return try await get("/v1/local/player/state", baseURL: localBaseURL)
        }
        return try await get("/v1/local/player/state?artwork=0", baseURL: localBaseURL)
    }

    public func sendPlayerControl(_ control: PlayerControl) async throws -> PlayerControlResponse {
        try await post(control.endpointPath, baseURL: localBaseURL, body: EmptyBody())
    }

    public func lyrics(for track: Track) async throws -> LyricsResponse {
        var items = [
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist)
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album", value: track.album))
        }
        if let durationMs = track.durationMs, durationMs > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int((Double(durationMs) / 1_000).rounded()))))
        }
        return try await get(path("/v1/local/lyrics", queryItems: items), baseURL: localBaseURL)
    }

    public func searchLyrics(title: String, artist: String, durationSeconds: Int?, limit: Int) async throws -> LyricsSearchResponse {
        var items = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "limit", value: String(max(1, limit)))
        ]
        if !artist.isEmpty {
            items.append(URLQueryItem(name: "artist", value: artist))
        }
        if let durationSeconds, durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: String(durationSeconds)))
        }
        return try await get(path("/v1/local/lyrics/search", queryItems: items), baseURL: localBaseURL)
    }

    public func cacheLyrics(_ candidate: LyricsCandidate, for track: Track) async throws -> LyricsResponse {
        let durationSeconds = track.durationMs.map { Int((Double($0) / 1_000).rounded()) }
        return try await post(
            "/v1/local/lyrics/cache",
            baseURL: localBaseURL,
            body: LyricsCacheSelectionRequest(
                title: track.title,
                artist: track.artist,
                album: track.album,
                durationSeconds: durationSeconds,
                candidate: candidate
            )
        )
    }

    public func resolveContext(_ request: ContextResolveRequest) async throws -> ContextSnapshot {
        try await post("/v1/context/resolve", baseURL: coreBaseURL, body: request)
    }

    public func createRadioSession(context: ContextSnapshot) async throws -> RadioSessionResponse {
        try await post("/v1/radio/sessions", baseURL: coreBaseURL, body: RadioSessionRequest(contextSnapshot: context, streamComment: false))
    }

    public func streamDJComment(sessionId: String) -> AsyncStream<DJCommentStreamEvent> {
        AsyncStream { continuation in
            Task {
                do {
                    var request = URLRequest(url: makeURL("/v1/radio/sessions/\(sessionId)/dj-comment/stream", baseURL: coreBaseURL))
                    request.httpMethod = "POST"
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse,
                          (200..<300).contains(httpResponse.statusCode) else {
                        continuation.finish()
                        return
                    }

                    var eventName = ""
                    var dataLines: [String] = []
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            yieldStreamEvent(eventName: eventName, data: dataLines.joined(), continuation: continuation)
                            eventName = ""
                            dataLines.removeAll()
                            continue
                        }
                        if line.hasPrefix("event:") {
                            eventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                        }
                    }
                    if !dataLines.isEmpty {
                        yieldStreamEvent(eventName: eventName, data: dataLines.joined(), continuation: continuation)
                    }
                } catch {
                }
                continuation.finish()
            }
        }
    }

    private func get<T: Decodable>(_ rawPath: String, baseURL: URL) async throws -> T {
        let (data, response) = try await session.data(from: makeURL(rawPath, baseURL: baseURL))
        try validate(response)
        return try decoder.decode(T.self, from: data)
    }

    private func post<T: Decodable, Body: Encodable>(_ rawPath: String, baseURL: URL, body: Body) async throws -> T {
        var request = URLRequest(url: makeURL(rawPath, baseURL: baseURL))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        let (data, response) = try await session.data(for: request)
        try validate(response)
        return try decoder.decode(T.self, from: data)
    }

    private func makeURL(_ rawPath: String, baseURL: URL) -> URL {
        URL(string: rawPath, relativeTo: baseURL)!.absoluteURL
    }

    private func path(_ rawPath: String, queryItems: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.path = rawPath
        components.queryItems = queryItems
        return components.string ?? rawPath
    }

    private func validate(_ response: URLResponse) throws {
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    private func yieldStreamEvent(
        eventName: String,
        data: String,
        continuation: AsyncStream<DJCommentStreamEvent>.Continuation
    ) {
        guard !data.isEmpty,
              let payload = try? decoder.decode(StreamPayload.self, from: Data(data.utf8)) else {
            return
        }
        if eventName == "done" {
            continuation.yield(.done(payload.text ?? ""))
        } else if let delta = payload.delta, !delta.isEmpty {
            continuation.yield(.delta(delta))
        }
    }
}

private struct ItemsResponse<T: Decodable>: Decodable {
    let items: [T]
}

private struct EmptyBody: Encodable {}

private struct LyricsCacheSelectionRequest: Encodable {
    let title: String
    let artist: String
    let album: String
    let durationSeconds: Int?
    let candidate: LyricsCandidate
}

struct RadioSessionRequest: Encodable {
    let contextSnapshot: ContextSnapshot
    let streamComment: Bool
}

private struct StreamPayload: Decodable {
    let delta: String?
    let text: String?
}
