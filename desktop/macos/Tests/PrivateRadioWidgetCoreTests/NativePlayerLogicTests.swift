import Foundation
import Testing
@testable import PrivateRadioWidgetCore

@Test func nativePlayerLyricsAndCoreContract() throws {
    #expect(WidgetLyricsControl.nudgeStepMilliseconds == 1_000)
    #expect(resolvePreviousPlayerAction(positionMs: 3_200) == .restart)
    #expect(resolvePreviousPlayerAction(positionMs: 3_000) == .previous)

    let progress = buildPlaybackProgress(positionMs: 65_000, durationMs: 260_000)
    #expect(progress.percent == 25)
    #expect(formatPlaybackTimestamp(30_000) == "00:30")
    #expect(formatRemainingTimestamp(positionMs: 30_000, durationMs: 200_000) == "−02:50")
    #expect(formatTrackSubtitle(artist: "Ado", album: "Shinka - Single", appRunning: true) == "Ado — Shinka - Single")
    #expect(formatTrackSubtitle(artist: "Ado", album: "", appRunning: true) == "Ado")

    let lines = [
        LyricLine(timeMs: 1_000, text: "第一句"),
        LyricLine(timeMs: 3_000, text: "第二句"),
        LyricLine(timeMs: 5_000, text: "第三句")
    ]
    let visible = visibleLyrics(lines: lines, positionMs: 3_500)
    #expect(visible.map(\.isActive) == [false, true, false])

    let data = """
    {
      "recommendationText": "演唱、歌词和出处已经整理好。",
      "songPortrait": {
        "accent": "近",
        "headline": "细腻气声与克制力度表达出压抑后的释然。",
        "observations": [
          {"label":"演唱","text":"歌手以细腻气声和克制力度表达压抑后的释然。"},
          {"label":"歌词","text":"歌词讲述叙述者告别一段关系并重新理解自己。"},
          {"label":"出处","text":"未查到动漫或电视剧关联。"}
        ],
        "artist": {"name":"林宥嘉","insight":"演唱技巧和情感表达已合并到点评。"}
      }
    }
    """.data(using: .utf8)!
    let issue = try JSONDecoder().decode(StationIssue.self, from: data)
    #expect(issue.songPortrait.observations.map(\.label) == ["演唱", "歌词", "出处"])
    #expect(songPortraitDisplayObservations(issue.songPortrait).map(\.label) == ["演唱", "歌词", "出处"])

    let sonyPacket = SonyPacket(
        dataType: SonyDataType.command,
        sequence: 1,
        payload: [0xD8, 0xD1, 0x01, 0x3C, 0x3D, 0x3E]
    )
    let framedData = SonyFraming.encode(sonyPacket)
    let parser = SonyFrameParser()
    let splitIndex = framedData.count / 2
    #expect(parser.feed(framedData.prefix(splitIndex)).isEmpty)
    #expect(parser.feed(framedData.suffix(from: splitIndex)) == [sonyPacket])

    let devServices = WidgetService.defaults(
        projectRoot: URL(fileURLWithPath: "/tmp/private-radio-dev"),
        bundleURL: URL(fileURLWithPath: "/tmp/no-bundle.app")
    )
    #expect(devServices.count == 2)
    for service in devServices {
        #expect(service.launchArguments.contains("-ldflags=-linkmode=external"))
    }

    let appSupport = WidgetConfiguration.applicationSupportRoot(home: URL(fileURLWithPath: "/Users/tester"))
    #expect(appSupport.path == "/Users/tester/Library/Application Support/PrivateRadioWidget")

    let topRight = WidgetWindowSizePreference.defaultTopRightOrigin(
        windowWidth: 320,
        windowHeight: 500,
        visibleMinX: 0,
        visibleMinY: 0,
        visibleWidth: 1920,
        visibleHeight: 1050
    )
    #expect(topRight == WidgetWindowOrigin(x: 1600, y: 550))
}
