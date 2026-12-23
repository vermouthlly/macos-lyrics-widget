import AppKit
import PrivateRadioWidgetCore
import SwiftUI

struct PrivateRadioWidgetView: View {
    @ObservedObject var store: PrivateRadioStore

    var body: some View {
        let trackKey = stationIssueTrackKey(store.state.localPlayer.currentTrack)
        VStack(spacing: store.state.lyricsOnly ? 6 : 12) {
            toolbar

            if !store.state.lyricsOnly {
                AppleMusicNowPlayingHeader(store: store)
                    .id("now-playing-\(trackKey)")
            }

            LyricsPanel(store: store)
                .id("lyrics-\(store.state.lyrics.trackKey)")
                .layoutPriority(store.state.lyricsOnly ? 1 : 0)

            if !store.state.lyricsOnly, store.state.localPlayer.currentTrack != nil {
                SongPortraitPanel(store: store)
                    .id("song-portrait-\(trackKey)-\(store.state.sessionId)")
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, store.state.lyricsOnly ? 14 : 16)
        .padding(.vertical, store.state.lyricsOnly ? 10 : 14)
        .frame(maxWidth: .infinity, minHeight: CGFloat(WidgetWindowMetrics.lyricsOnlyMinHeight), maxHeight: .infinity)
        .background(fallbackWindowSurface)
        .sheet(isPresented: Binding(
            get: { store.state.lyricsSearchOpen },
            set: { if !$0 { store.closeLyricsSearch() } }
        )) {
            LyricsSearchSheet(store: store)
        }
    }

    @ViewBuilder
    private var fallbackWindowSurface: some View {
        if #available(macOS 26.0, *) {
            // Hosted directly inside a native NSGlassEffectView window surface on macOS 26+.
            Color.clear
        } else {
            let shape = RoundedRectangle(cornerRadius: CGFloat(WidgetWindowMetrics.cornerRadius), style: .continuous)
            shape
                .fill(.ultraThinMaterial)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
                )
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button {
                store.toggleLyricsOnlyMode()
            } label: {
                Image(systemName: store.state.lyricsOnly ? "chevron.down" : "chevron.up")
            }
            .buttonStyle(GlassToolbarIconButtonStyle(size: 24))
            .help(store.state.lyricsOnly ? "展开播放器" : "收起为歌词")

            Button {
                store.openLyricsSearch()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(GlassToolbarIconButtonStyle(size: 24))
            .help("搜索歌词")

            if store.state.lyricsOnly {
                HStack(spacing: 2) {
                    compactTransportButton("backward.fill", label: "上一首", action: .previous)
                    compactTransportButton(
                        store.state.listeningSnapshot.isPlaying ? "pause.fill" : "play.fill",
                        label: store.state.listeningSnapshot.isPlaying ? "暂停" : "播放",
                        action: .playpause
                    )
                    compactTransportButton("forward.fill", label: "下一首", action: .next)
                }
                .padding(.leading, 2)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Text(currentTrackTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(currentTrackTitle)

                    PlaybackStatusIndicator(
                        kind: playbackStatusKind(
                            playerState: store.state.localPlayer.playerState,
                            isPlaying: store.state.listeningSnapshot.isPlaying
                        ),
                        compact: true
                    )
                }
            } else {
                Spacer()
            }
        }
    }

    private var currentTrackTitle: String {
        let title = store.state.localPlayer.currentTrack?.title
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "未播放" : title
    }

    private func compactTransportButton(
        _ systemName: String,
        label: String,
        action: PlayerControl
    ) -> some View {
        Button {
            Task { await store.sendPlayerControl(action) }
        } label: {
            Image(systemName: systemName)
                .font(.system(size: action == .playpause ? 12 : 11, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .buttonStyle(GlassTransportButtonStyle(hoverSize: 24))
        .disabled(store.state.playerBusy)
        .help(label)
    }
}

/// Top playback card modeled after Apple Music's macOS Liquid Glass player layout:
/// large rounded artwork on the left; track title, artist — album, animated waveform,
/// clean borderless transport controls, and capsule scrubber with elapsed/remaining timestamps on the right.
private struct AppleMusicNowPlayingHeader: View {
    @ObservedObject var store: PrivateRadioStore

    var body: some View {
        let track = store.state.localPlayer.currentTrack
        let trackKey = stationIssueTrackKey(track)
        let timing = store.currentPlaybackTiming()
        let titleText = (track?.title.isEmpty == false) ? (track?.title ?? "") : "本地 Music 未播放"
        let subtitleText = formatTrackSubtitle(
            artist: track?.artist,
            album: track?.album,
            appRunning: store.state.localPlayer.appRunning
        )

        HStack(alignment: .center, spacing: 14) {
            ArtworkView(source: nowPlayingArtworkSource(track: track))
                .frame(width: 96, height: 96)
                .id("artwork-\(trackKey)")

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(titleText)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .id("title-\(trackKey)")

                        Text(subtitleText)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .id("artist-\(trackKey)")
                    }

                    Spacer(minLength: 4)

                    PlaybackStatusIndicator(
                        kind: playbackStatusKind(
                            playerState: store.state.localPlayer.playerState,
                            isPlaying: store.state.listeningSnapshot.isPlaying
                        ),
                        compact: false
                    )
                    .padding(.top, 2)
                }

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    transportButton("backward.fill", size: 17, label: "上一首", action: .previous)
                    Spacer(minLength: 10)
                    transportButton(
                        store.state.listeningSnapshot.isPlaying ? "pause.fill" : "play.fill",
                        size: 22,
                        label: store.state.listeningSnapshot.isPlaying ? "暂停" : "播放",
                        action: .playpause
                    )
                    .keyboardShortcut(.space, modifiers: [])
                    Spacer(minLength: 10)
                    transportButton("forward.fill", size: 17, label: "下一首", action: .next)
                    Spacer(minLength: 0)
                }
                .disabled(store.state.playerBusy)

                VStack(spacing: 5) {
                    LiquidPlaybackBar(progress: timing.percent / 100.0)
                        .id("progress-\(trackKey)")

                    HStack {
                        Text(formatPlaybackTimestamp(timing.positionMs))
                        Spacer()
                        Text(formatRemainingTimestamp(positionMs: timing.positionMs, durationMs: timing.durationMs))
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 2)
    }

    private func transportButton(
        _ systemName: String,
        size: CGFloat,
        label: String,
        action: PlayerControl
    ) -> some View {
        Button {
            Task { await store.sendPlayerControl(action) }
        } label: {
            transportSymbol(systemName, size: size)
        }
        .buttonStyle(GlassTransportButtonStyle(hoverSize: 34))
        .help(label)
    }

    @ViewBuilder
    private func transportSymbol(_ systemName: String, size: CGFloat) -> some View {
        let icon = Image(systemName: systemName)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.primary)
        if #available(macOS 14.0, *) {
            icon.contentTransition(.symbolEffect(.replace))
        } else {
            icon
        }
    }
}

private struct LiquidPlaybackBar: View {
    let progress: Double

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        GeometryReader { geometry in
            let fillWidth = max(0, geometry.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.16))

                if fillWidth > 0 {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    LiquidGlassPalette.appleMusicAccent,
                                    LiquidGlassPalette.appleMusicAccentSoft
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(fillWidth, 5))
                }
            }
        }
        .frame(height: 5)
        .animation(.linear(duration: 0.35), value: clamped)
    }
}

private struct PlaybackStatusIndicator: View {
    let kind: PlaybackStatusKind
    var compact: Bool = false

    var body: some View {
        switch kind {
        case .playingBars:
            PlayingBarsView(compact: compact)
                .foregroundStyle(.secondary)
        case .paused:
            Image(systemName: "pause.fill")
                .font(.system(size: compact ? 10 : 12, weight: .semibold))
                .foregroundStyle(.secondary.opacity(0.75))
                .frame(width: compact ? 14 : 22, height: compact ? 14 : 18)
        case .stopped:
            Image(systemName: "waveform")
                .font(.system(size: compact ? 11 : 13, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: compact ? 14 : 22, height: compact ? 14 : 18)
        }
    }
}

private struct PlayingBarsView: View {
    var compact: Bool = false
    @State private var animate = false

    private var lowHeights: [CGFloat] {
        compact ? [4, 9, 6, 10, 5] : [5, 11, 7, 13, 6]
    }

    private var highHeights: [CGFloat] {
        compact ? [9, 5, 11, 6, 9] : [12, 6, 15, 7, 11]
    }

    var body: some View {
        HStack(alignment: .center, spacing: compact ? 1.5 : 2) {
            ForEach(0..<5, id: \.self) { index in
                Capsule(style: .continuous)
                    .frame(width: compact ? 1.8 : 2.2, height: animate ? highHeights[index] : lowHeights[index])
                    .animation(
                        .easeInOut(duration: 0.44)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.08),
                        value: animate
                    )
            }
        }
        .frame(width: compact ? 16 : 22, height: compact ? 14 : 18)
        .onAppear {
            animate = true
        }
    }
}

private struct LyricsPanel: View {
    @ObservedObject var store: PrivateRadioStore

    var body: some View {
        let lines = store.currentVisibleLyrics()
        let content = VStack(spacing: store.state.lyricsOnly ? 4 : 5) {
            if lines.isEmpty {
                Text(store.state.lyrics.message.isEmpty ? "当前没有可以同步的歌词。" : store.state.lyrics.message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.state.lyrics.searchMode == "plain" {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line.text)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary.opacity(0.9))
                                .lineLimit(nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text)
                        .font(.system(size: line.isActive ? 14.5 : 12.5, weight: line.isActive ? .semibold : .regular))
                        .foregroundStyle(line.isActive ? Color.primary : Color.secondary.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity)
                        .opacity(line.isPlaceholder ? 0 : 1)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: store.state.lyricsOnly ? 68 : 82)
        .padding(.vertical, store.state.lyricsOnly ? 4 : 10)
        .padding(.horizontal, store.state.lyricsOnly ? 4 : 12)

        if store.state.lyricsOnly {
            content
        } else {
            content
                .liquidGlassCard(cornerRadius: 16)
        }
    }
}

private struct SongPortraitPanel: View {
    @ObservedObject var store: PrivateRadioStore

    var body: some View {
        let observations = songPortraitDisplayObservations(store.miniRecommendations().songPortrait)

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(observations.enumerated()), id: \.offset) { index, observation in
                    VStack(alignment: .leading, spacing: 4) {
                        if !observation.label.isEmpty {
                            Text(observation.label)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(0.07))
                                )
                        }
                        Text(observation.text)
                            .font(.system(size: 13))
                            .foregroundStyle(.primary.opacity(0.92))
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if index < observations.count - 1 {
                        Divider()
                            .opacity(0.35)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .liquidGlassCard(cornerRadius: 16)
    }
}

private struct LyricsSearchSheet: View {
    @ObservedObject var store: PrivateRadioStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("歌词搜索")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    store.closeLyricsSearch()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(GlassToolbarIconButtonStyle(size: 26))
            }

            VStack(spacing: 8) {
                TextField("标题", text: Binding(
                    get: { store.state.lyricsSearchTitle },
                    set: { store.updateLyricsSearchTitle($0) }
                ))
                .textFieldStyle(.roundedBorder)

                TextField("歌手", text: Binding(
                    get: { store.state.lyricsSearchArtist },
                    set: { store.updateLyricsSearchArtist($0) }
                ))
                .textFieldStyle(.roundedBorder)
            }

            HStack {
                Button {
                    Task { await store.searchLyricsCandidates() }
                } label: {
                    Label("搜索歌词", systemImage: "magnifyingglass")
                }
                .adaptiveGlassButton(prominent: true)
                .disabled(store.state.lyricsSearchStatus == "loading")

                if !store.state.lyricsSearchMessage.isEmpty {
                    Text(store.state.lyricsSearchMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            ZStack {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(store.state.lyricsSearchResults.enumerated()), id: \.offset) { index, candidate in
                            Button {
                                Task { await store.applyLyricsCandidate(at: index) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(candidate.track.title.isEmpty ? "未知标题" : candidate.track.title)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Text(candidate.track.artist.isEmpty ? "未知歌手" : candidate.track.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .liquidGlassCard(cornerRadius: 10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                }

                if store.state.lyricsSearchStatus == "loading" {
                    ProgressView("正在搜索歌词…")
                        .controlSize(.small)
                }
            }
            .frame(minHeight: 168)
        }
        .padding(18)
        .frame(width: 372, height: 392)
    }
}

private struct ArtworkView: View {
    let source: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Group {
            if let image = imageFromDataURL(source) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let url = URL(string: source), !source.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 8, x: 0, y: 4)
    }

    private var placeholder: some View {
        ZStack {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
            Image(systemName: "music.note")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func imageFromDataURL(_ value: String) -> NSImage? {
        guard value.hasPrefix("data:"),
              let comma = value.firstIndex(of: ",") else {
            return nil
        }
        let dataPart = String(value[value.index(after: comma)...])
        guard let data = Data(base64Encoded: dataPart) else {
            return nil
        }
        return NSImage(data: data)
    }
}
