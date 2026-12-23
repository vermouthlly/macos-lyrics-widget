# Kimi Song Portrait Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the lower Kimi paragraph with a structured song portrait that highlights the song's characteristics and artist context while keeping the existing player UI unchanged.

**Architecture:** Add `songPortrait` to the backend `stationIssue` JSON contract, keep `recommendationText` for compatibility, and render the new field in a dedicated SwiftUI panel. Kimi synchronous generation should parse structured JSON when possible; all failure paths fall back to deterministic local portrait data.

**Tech Stack:** Go HTTP service in `internal/core`, Moonshot/Kimi client in `internal/core/dj_comment.go`, Swift models and SwiftUI views under `desktop/macos/Sources/PrivateRadioWidgetCore` and `desktop/macos/Sources/PrivateRadioWidget`.

---

## File Structure

- Modify `internal/core/server.go`: add `songPortrait` structs to `stationIssue`, build fallback portraits, and attach portrait data in session responses.
- Modify `internal/core/dj_comment.go`: add structured Kimi JSON prompt and parsing for sync generation while keeping stream text behavior.
- Modify `internal/core/server_test.go`: cover fallback portrait, structured Kimi response, and invalid Kimi fallback.
- Modify `desktop/macos/Sources/PrivateRadioWidgetCore/Models/NativeRadioModels.swift`: add Swift `SongPortrait` models and defaults.
- Modify `desktop/macos/Sources/PrivateRadioWidgetCore/Support/NativeRadioLogic.swift`: return portrait data from `MiniRecommendations`.
- Modify `desktop/macos/Sources/PrivateRadioWidgetCore/Stores/PrivateRadioStore.swift`: preserve portrait when streaming text updates arrive.
- Modify `desktop/macos/Sources/PrivateRadioWidget/Views/PrivateRadioWidgetView.swift`: replace `KimiCommentPanel` body with `SongPortraitPanel` rendering.
- Modify `desktop/macos/Tests/PrivateRadioWidgetCoreTests/NativePlayerLogicTests.swift`: add decode and logic tests.
- Modify `desktop/macos/Tests/PrivateRadioWidgetCoreTests/PrivateRadioStoreTests.swift`: add streaming-preserves-portrait test.

This workspace is not a git checkout, so do not run commit commands here. If executing in a real git checkout, commit after each task.

---

### Task 1: Backend Fallback Song Portrait Contract

**Files:**
- Modify: `internal/core/server.go`
- Test: `internal/core/server_test.go`

- [ ] **Step 1: Write the failing backend fallback test**

Add a test near `TestCreateRadioSessionReturnsRecommendations`:

```go
func TestCreateRadioSessionIncludesFallbackSongPortrait(t *testing.T) {
	server := NewServer(Config{DJCommenter: nil})

	rec := performJSONRequest(t, server.Handler(), http.MethodPost, "/v1/radio/sessions", map[string]any{
		"contextSnapshot": map[string]any{
			"weather": map[string]any{
				"condition":   "Clouds",
				"temperature": 20,
				"city":        "当前位置",
			},
			"listeningSnapshot": map[string]any{
				"isPlaying": true,
				"currentTrack": map[string]any{
					"title":  "垃圾宝贝",
					"artist": "林宥嘉",
					"album":  "垃圾宝贝 - Single",
				},
			},
		},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d, body=%s", rec.Code, rec.Body.String())
	}

	var payload struct {
		StationIssue struct {
			SongPortrait struct {
				Accent       string `json:"accent"`
				Headline     string `json:"headline"`
				Observations []struct {
					Label string `json:"label"`
					Text  string `json:"text"`
				} `json:"observations"`
				Artist struct {
					Name    string `json:"name"`
					Insight string `json:"insight"`
				} `json:"artist"`
			} `json:"songPortrait"`
		} `json:"stationIssue"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	portrait := payload.StationIssue.SongPortrait
	if portrait.Headline == "" {
		t.Fatalf("expected portrait headline, got %+v", portrait)
	}
	if len(portrait.Observations) < 2 {
		t.Fatalf("expected at least two observations, got %+v", portrait.Observations)
	}
	if portrait.Artist.Name != "林宥嘉" || portrait.Artist.Insight == "" {
		t.Fatalf("expected artist insight, got %+v", portrait.Artist)
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run:

```bash
go test ./internal/core -run TestCreateRadioSessionIncludesFallbackSongPortrait -count=1
```

Expected: fail because `songPortrait` is missing from the response.

- [ ] **Step 3: Add backend structs and fallback builder**

In `internal/core/server.go`, extend `stationIssue` and add structs:

```go
type stationIssue struct {
	Title              string                  `json:"title"`
	Dek                string                  `json:"dek"`
	HeroArtwork        string                  `json:"heroArtwork"`
	EditorNote         string                  `json:"editorNote"`
	RecommendationText string                  `json:"recommendationText"`
	SongPortrait       songPortrait            `json:"songPortrait"`
	Sections           []recommendationSection `json:"sections"`
}

type songPortrait struct {
	Accent       string                    `json:"accent"`
	Headline     string                    `json:"headline"`
	Observations []songPortraitObservation `json:"observations"`
	Artist       songPortraitArtist        `json:"artist"`
}

type songPortraitObservation struct {
	Label string `json:"label"`
	Text  string `json:"text"`
}

type songPortraitArtist struct {
	Name    string `json:"name"`
	Insight string `json:"insight"`
}
```

In `buildStationIssueBase`, set:

```go
fallbackText := recommendationText(snapshot)
portrait := fallbackSongPortrait(snapshot, fallbackText)

return stationIssue{
	Title:              heroTitle,
	Dek:                dek,
	HeroArtwork:        heroArtwork,
	EditorNote:         editorNote,
	RecommendationText: fallbackText,
	SongPortrait:       portrait,
	Sections:           sections,
}
```

Add helpers:

```go
func fallbackSongPortrait(snapshot contextSnapshot, recommendation string) songPortrait {
	listening := snapshot.ListeningSnapshot
	title := "当前歌曲"
	artist := "这位歌手"
	if listening.CurrentTrack != nil {
		title = defaultString(listening.CurrentTrack.Title, title)
		artist = defaultString(listening.CurrentTrack.Artist, artist)
	}
	headline := firstSentence(recommendation)
	if headline == "" {
		headline = fmt.Sprintf("《%s》适合被轻轻听见，重点在声音、情绪和留白。", title)
	}
	return songPortrait{
		Accent:   "近",
		Headline: headline,
		Observations: []songPortraitObservation{
			{Label: "声音", Text: fmt.Sprintf("%s 的声音是这首歌最先靠近人的部分，适合把注意力放在人声质地上。", artist)},
			{Label: "情绪", Text: "它不急着把情绪推满，而是保留一点空间，让听的人自己走进去。"},
			{Label: "听法", Text: "适合安静地听，不需要马上分析歌词，先让旋律和语气慢慢浮起来。"},
		},
		Artist: songPortraitArtist{
			Name:    artist,
			Insight: fmt.Sprintf("%s 的关键在于表达方式；这里先保留和当前歌曲相关的听感，不做冗长履历。", artist),
		},
	}
}

func firstSentence(value string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		return ""
	}
	for _, sep := range []string{"。", "！", "？"} {
		if index := strings.Index(value, sep); index >= 0 {
			return strings.TrimSpace(value[:index+len(sep)])
		}
	}
	if len([]rune(value)) > 48 {
		runes := []rune(value)
		return string(runes[:48]) + "。"
	}
	return value
}
```

- [ ] **Step 4: Run the fallback test**

Run:

```bash
go test ./internal/core -run TestCreateRadioSessionIncludesFallbackSongPortrait -count=1
```

Expected: pass.

---

### Task 2: Structured Kimi JSON Parsing

**Files:**
- Modify: `internal/core/dj_comment.go`
- Modify: `internal/core/server.go`
- Test: `internal/core/server_test.go`

- [ ] **Step 1: Write failing tests for Kimi structured output and invalid fallback**

Add:

```go
func TestCreateRadioSessionUsesStructuredSongPortraitFromKimi(t *testing.T) {
	commenter := &fakeDJCommenter{
		response: `{
			"recommendationText":"这首歌把林宥嘉的近距离声线放在最前面。",
			"songPortrait":{
				"accent":"近",
				"headline":"这首歌像把自嘲说得很轻，每句都有一点钝钝的疼。",
				"observations":[
					{"label":"声音","text":"人声贴得很近，重点不是炫技。"},
					{"label":"情绪","text":"它像一种想被懂但仍然保持体面的状态。"}
				],
				"artist":{"name":"林宥嘉","insight":"他的辨识度在于细腻、内收的叙事感。"}
			}
		}`,
	}
	server := NewServer(Config{DJCommenter: commenter})

	rec := performJSONRequest(t, server.Handler(), http.MethodPost, "/v1/radio/sessions", map[string]any{
		"contextSnapshot": map[string]any{
			"listeningSnapshot": map[string]any{
				"isPlaying": true,
				"currentTrack": map[string]any{
					"title":  "垃圾宝贝",
					"artist": "林宥嘉",
				},
			},
		},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d, body=%s", rec.Code, rec.Body.String())
	}

	var payload struct {
		StationIssue struct {
			RecommendationText string       `json:"recommendationText"`
			SongPortrait       songPortrait `json:"songPortrait"`
		} `json:"stationIssue"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if payload.StationIssue.RecommendationText != "这首歌把林宥嘉的近距离声线放在最前面。" {
		t.Fatalf("expected parsed recommendation text, got %q", payload.StationIssue.RecommendationText)
	}
	if payload.StationIssue.SongPortrait.Accent != "近" || payload.StationIssue.SongPortrait.Artist.Insight == "" {
		t.Fatalf("expected Kimi portrait, got %+v", payload.StationIssue.SongPortrait)
	}
}

func TestCreateRadioSessionFallsBackWhenStructuredKimiIsInvalid(t *testing.T) {
	server := NewServer(Config{DJCommenter: &fakeDJCommenter{response: "不是 JSON 的旧点评文本"}})

	rec := performJSONRequest(t, server.Handler(), http.MethodPost, "/v1/radio/sessions", map[string]any{
		"contextSnapshot": map[string]any{
			"listeningSnapshot": map[string]any{
				"isPlaying": true,
				"currentTrack": map[string]any{"title": "垃圾宝贝", "artist": "林宥嘉"},
			},
		},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d, body=%s", rec.Code, rec.Body.String())
	}

	var payload struct {
		StationIssue struct {
			RecommendationText string       `json:"recommendationText"`
			SongPortrait       songPortrait `json:"songPortrait"`
		} `json:"stationIssue"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if payload.StationIssue.RecommendationText != "不是 JSON 的旧点评文本" {
		t.Fatalf("expected old text to remain usable, got %q", payload.StationIssue.RecommendationText)
	}
	if payload.StationIssue.SongPortrait.Headline == "" {
		t.Fatalf("expected fallback portrait, got %+v", payload.StationIssue.SongPortrait)
	}
}
```

- [ ] **Step 2: Run tests to verify failure**

Run:

```bash
go test ./internal/core -run 'StructuredSongPortrait|StructuredKimiIsInvalid' -count=1
```

Expected: fail because JSON output is not parsed into `songPortrait`.

- [ ] **Step 3: Add parsed result helpers**

In `internal/core/dj_comment.go`, add:

```go
type djCommentResult struct {
	RecommendationText string       `json:"recommendationText"`
	SongPortrait       songPortrait `json:"songPortrait"`
}

func parseDJCommentResult(raw string, fallbackText string, fallbackPortrait songPortrait) djCommentResult {
	raw = strings.TrimSpace(strings.Trim(raw, "\"“”"))
	result := djCommentResult{}
	if err := json.Unmarshal([]byte(raw), &result); err != nil {
		text := cleanDJComment(raw)
		if text == "" {
			text = fallbackText
		}
		return djCommentResult{RecommendationText: text, SongPortrait: fallbackPortrait}
	}
	result.RecommendationText = cleanDJComment(result.RecommendationText)
	if result.RecommendationText == "" {
		result.RecommendationText = fallbackText
	}
	result.SongPortrait = normalizeSongPortrait(result.SongPortrait, fallbackPortrait)
	return result
}

func normalizeSongPortrait(value songPortrait, fallback songPortrait) songPortrait {
	if strings.TrimSpace(value.Accent) == "" {
		value.Accent = fallback.Accent
	}
	if strings.TrimSpace(value.Headline) == "" {
		value.Headline = fallback.Headline
	}
	cleanObservations := make([]songPortraitObservation, 0, len(value.Observations))
	for _, observation := range value.Observations {
		observation.Label = strings.TrimSpace(observation.Label)
		observation.Text = strings.TrimSpace(observation.Text)
		if observation.Label == "" || observation.Text == "" {
			continue
		}
		cleanObservations = append(cleanObservations, observation)
		if len(cleanObservations) >= 3 {
			break
		}
	}
	if len(cleanObservations) < 2 {
		cleanObservations = fallback.Observations
	}
	value.Observations = cleanObservations
	value.Artist.Name = strings.TrimSpace(value.Artist.Name)
	value.Artist.Insight = strings.TrimSpace(value.Artist.Insight)
	if value.Artist.Name == "" {
		value.Artist.Name = fallback.Artist.Name
	}
	if value.Artist.Insight == "" {
		value.Artist.Insight = fallback.Artist.Insight
	}
	return value
}
```

- [ ] **Step 4: Use structured parsing during session creation**

In `internal/core/server.go`, change `buildStationIssue` to keep fallback first, then enhance:

```go
func (s *Server) buildStationIssue(snapshot contextSnapshot) stationIssue {
	issue := buildStationIssueBase(snapshot)
	if s.djComments != nil {
		result := s.djComments.CommentResult(snapshot, issue.Sections, issue.RecommendationText, issue.SongPortrait)
		issue.RecommendationText = result.RecommendationText
		issue.SongPortrait = result.SongPortrait
	}
	return issue
}
```

In `internal/core/dj_comment.go`, add:

```go
func (s *DJCommentService) CommentResult(snapshot contextSnapshot, sections []recommendationSection, fallbackText string, fallbackPortrait songPortrait) djCommentResult {
	if s == nil || s.commenter == nil {
		return djCommentResult{RecommendationText: fallbackText, SongPortrait: fallbackPortrait}
	}
	input := buildDJCommentInput(snapshot, sections)
	key := djCommentCacheKey(input)
	if key != "" {
		s.mu.Lock()
		if cached := s.cache[key]; cached != "" {
			s.mu.Unlock()
			return parseDJCommentResult(cached, fallbackText, fallbackPortrait)
		}
		s.mu.Unlock()
	}
	ctx, cancel := context.WithTimeout(context.Background(), s.timeout)
	defer cancel()
	raw, err := s.commenter.Generate(ctx, input)
	if err != nil {
		log.Printf("dj comment fallback: %v", err)
		return djCommentResult{RecommendationText: fallbackText, SongPortrait: fallbackPortrait}
	}
	result := parseDJCommentResult(raw, fallbackText, fallbackPortrait)
	if key != "" {
		s.mu.Lock()
		s.cache[key] = raw
		s.mu.Unlock()
	}
	return result
}
```

Keep existing `Comment` as a compatibility wrapper:

```go
func (s *DJCommentService) Comment(snapshot contextSnapshot, sections []recommendationSection, fallback string) string {
	return s.CommentResult(snapshot, sections, fallback, fallbackSongPortrait(snapshot, fallback)).RecommendationText
}
```

- [ ] **Step 5: Update Kimi sync prompt to ask for JSON**

Add a new const:

```go
djPortraitSystemPrompt = "你是一位私人电台 DJ。只输出一个 JSON 对象，不要 Markdown、标题、解释或代码块。字段必须是 recommendationText 和 songPortrait。songPortrait 包含 accent、headline、observations、artist。recommendationText 是 80 到 140 字中文短点评；headline 是一句最核心听感；observations 是 2 到 3 条，每条有 label 和 text，label 只能是 声音、情绪、编曲、歌词、听法 之一；artist 包含 name 和 insight，insight 只写和当前歌曲有关的歌手重要信息。允许联网搜索核对歌曲、歌手、专辑或风格信息；不要堆资料，不要编造歌词，不要提桌面 App、工作状态、心情推断、场景标签或会议日程。"
```

In `Generate`, use `djPortraitSystemPrompt`. Leave `Stream` on `djCommentSystemPrompt`.

- [ ] **Step 6: Run backend tests**

Run:

```bash
go test ./internal/core -run 'SongPortrait|StructuredKimi|DJCommenter|SkipDJComment' -count=1
```

Expected: pass.

---

### Task 3: Swift Models and Logic

**Files:**
- Modify: `desktop/macos/Sources/PrivateRadioWidgetCore/Models/NativeRadioModels.swift`
- Modify: `desktop/macos/Sources/PrivateRadioWidgetCore/Support/NativeRadioLogic.swift`
- Modify: `desktop/macos/Sources/PrivateRadioWidgetCore/Stores/PrivateRadioStore.swift`
- Test: `desktop/macos/Tests/PrivateRadioWidgetCoreTests/NativePlayerLogicTests.swift`
- Test: `desktop/macos/Tests/PrivateRadioWidgetCoreTests/PrivateRadioStoreTests.swift`

- [ ] **Step 1: Write failing Swift decode and fallback tests**

In `NativePlayerLogicTests.swift`, add:

```swift
@Test func nativeStationIssueDecodesSongPortrait() throws {
    let data = """
    {
      "title": "私人音乐电台",
      "recommendationText": "短点评",
      "songPortrait": {
        "accent": "近",
        "headline": "这首歌像把自嘲说得很轻。",
        "observations": [
          {"label": "声音", "text": "人声贴得很近。"},
          {"label": "情绪", "text": "情绪克制但有重量。"}
        ],
        "artist": {"name": "林宥嘉", "insight": "他的辨识度在于细腻、内收的叙事感。"}
      }
    }
    """.data(using: .utf8)!

    let issue = try JSONDecoder().decode(StationIssue.self, from: data)

    #expect(issue.songPortrait.accent == "近")
    #expect(issue.songPortrait.headline == "这首歌像把自嘲说得很轻。")
    #expect(issue.songPortrait.observations.count == 2)
    #expect(issue.songPortrait.artist.name == "林宥嘉")
}

@Test func nativeMiniRecommendationsFallsBackToSongPortraitFromText() {
    let issue = StationIssue(recommendationText: "今晚适合低声一点。")
    let mini = buildMiniRecommendations(stationIssue: issue)

    #expect(mini.songPortrait.headline == "今晚适合低声一点。")
    #expect(mini.songPortrait.observations.count >= 2)
}
```

In `PrivateRadioStoreTests.swift`, add:

```swift
@Test @MainActor func storeStreamingTextPreservesSongPortrait() async {
    let track = Track(title: "垃圾宝贝", artist: "林宥嘉", album: "", persistentId: nil, durationMs: 265_000, artworkDataUrl: nil)
    let local = FakeLocalAgentClient(playerStates: [
        PlayerState(appRunning: true, playerState: "playing", currentTrack: track, positionMs: 1_000, automationAvailable: true, accessibilityAvailable: true)
    ])
    let core = FakeCoreClient(events: [.delta("新的点评")], sessionRecommendationText: "")
    let store = PrivateRadioStore(
        localAgent: local,
        core: core,
        weatherResolver: FixedWeatherResolver(weather: .fallback),
        nowMilliseconds: { 1_000 }
    )
    store.state.stationIssue = StationIssue(
        recommendationText: "",
        songPortrait: SongPortrait(
            accent: "近",
            headline: "旧画像保留",
            observations: [
                SongPortraitObservation(label: "声音", text: "人声贴近。"),
                SongPortraitObservation(label: "情绪", text: "情绪克制。")
            ],
            artist: SongPortraitArtist(name: "林宥嘉", insight: "歌手信息保留。")
        )
    )

    store.state.stationIssue = mergeStationIssueText(store.state.stationIssue, text: "新的点评")

    #expect(store.state.stationIssue?.recommendationText == "新的点评")
    #expect(store.state.stationIssue?.songPortrait.headline == "旧画像保留")
}
```

- [ ] **Step 2: Run Swift tests to verify failure**

Run:

```bash
swift test --package-path desktop/macos --filter 'SongPortrait|PreservesSongPortrait'
```

Expected: fail because Swift models do not contain portrait fields.

- [ ] **Step 3: Add Swift portrait models**

In `NativeRadioModels.swift`, add:

```swift
public struct SongPortrait: Codable, Equatable, Sendable {
    public var accent: String
    public var headline: String
    public var observations: [SongPortraitObservation]
    public var artist: SongPortraitArtist

    public init(accent: String = "近", headline: String = "", observations: [SongPortraitObservation] = [], artist: SongPortraitArtist = SongPortraitArtist()) {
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
```

Extend `StationIssue`:

```swift
public var songPortrait: SongPortrait
```

Update its init and decoder:

```swift
self.songPortrait = try container.decodeIfPresent(SongPortrait.self, forKey: .songPortrait)
    ?? fallbackSongPortrait(recommendationText: recommendationText, artist: "")
```

Add `songPortrait` to `MiniRecommendations`.

- [ ] **Step 4: Add pure fallback and merge helpers**

In `NativeRadioLogic.swift`, add these pure helpers:

```swift
public func fallbackSongPortrait(recommendationText: String, artist: String) -> SongPortrait {
    let text = recommendationText.trimmingCharacters(in: .whitespacesAndNewlines)
    let artistName = artist.trimmingCharacters(in: .whitespacesAndNewlines)
    let safeArtist = artistName.isEmpty ? "这位歌手" : artistName
    return SongPortrait(
        accent: "近",
        headline: text.isEmpty ? "这首歌适合被轻轻听见，重点在声音、情绪和留白。" : firstSentence(text),
        observations: [
            SongPortraitObservation(label: "声音", text: "\(safeArtist) 的声音是这首歌最先靠近人的部分。"),
            SongPortraitObservation(label: "情绪", text: "它不急着把情绪推满，而是保留一点空间。"),
            SongPortraitObservation(label: "听法", text: "适合安静地听，先让旋律和语气慢慢浮起来。")
        ],
        artist: SongPortraitArtist(name: safeArtist, insight: "\(safeArtist) 的重要信息会优先和当前歌曲的听感相关，而不是展开成长篇履历。")
    )
}

public func firstSentence(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    for mark in ["。", "！", "？"] {
        if let range = trimmed.range(of: mark) {
            return String(trimmed[..<range.upperBound])
        }
    }
    return trimmed
}

public func mergeStationIssueText(_ issue: StationIssue?, text: String) -> StationIssue {
    var nextIssue = issue ?? StationIssue.nativeFallback()
    nextIssue.recommendationText = text
    return nextIssue
}
```

Update `PrivateRadioStore` to call this pure helper when streaming text updates arrive, then remove the old private merge method if it only duplicates this logic.

- [ ] **Step 5: Run Swift logic tests**

Run:

```bash
swift test --package-path desktop/macos --filter 'SongPortrait|PreservesSongPortrait'
```

Expected: pass.

---

### Task 4: SwiftUI Song Portrait Panel

**Files:**
- Modify: `desktop/macos/Sources/PrivateRadioWidget/Views/PrivateRadioWidgetView.swift`
- Test: `desktop/macos/Tests/PrivateRadioWidgetCoreTests/NativePlayerLogicTests.swift`

- [ ] **Step 1: Write logic test for panel inputs**

Add a test in `NativePlayerLogicTests.swift`:

```swift
@Test func nativeSongPortraitPanelUsesPortraitBeforeLongText() {
    let portrait = SongPortrait(
        accent: "近",
        headline: "这首歌像把自嘲说得很轻。",
        observations: [
            SongPortraitObservation(label: "声音", text: "人声贴得很近。"),
            SongPortraitObservation(label: "情绪", text: "情绪克制但有重量。")
        ],
        artist: SongPortraitArtist(name: "林宥嘉", insight: "他的辨识度在于细腻、内收的叙事感。")
    )

    #expect(songPortraitDisplayTitle(trackTitle: "垃圾宝贝", artist: "林宥嘉") == "垃圾宝贝 · 林宥嘉")
    #expect(songPortraitDisplayObservations(portrait).map(\.label) == ["声音", "情绪"])
}
```

- [ ] **Step 2: Add display helpers**

In `NativeRadioLogic.swift`, add:

```swift
public func songPortraitDisplayTitle(trackTitle: String, artist: String) -> String {
    let title = trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
    if title.isEmpty {
        return artist.isEmpty ? "当前歌曲" : artist
    }
    if artist.isEmpty {
        return title
    }
    return "\(title) · \(artist)"
}

public func songPortraitDisplayObservations(_ portrait: SongPortrait) -> [SongPortraitObservation] {
    portrait.observations.filter {
        !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
```

- [ ] **Step 3: Replace lower panel UI**

In `PrivateRadioWidgetView.swift`, replace `KimiCommentPanel` internals with:

```swift
private struct KimiCommentPanel: View {
    @ObservedObject var store: PrivateRadioStore

    var body: some View {
        let mini = store.miniRecommendations()
        let portrait = mini.songPortrait
        let track = store.state.localPlayer.currentTrack
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SONG PORTRAIT")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.green)
                    Text(songPortraitDisplayTitle(trackTitle: track?.title ?? "", artist: track?.artist ?? portrait.artist.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(portrait.accent.isEmpty ? "近" : portrait.accent)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.green)
                    .frame(width: 44, height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }

            Text(store.state.loading || (store.state.commentStreaming && portrait.headline.isEmpty)
                 ? "Kimi 正在整理这首歌的声音、情绪和歌手信息..."
                 : portrait.headline)
                .font(.headline)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 7) {
                ForEach(Array(songPortraitDisplayObservations(portrait).enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text(item.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .frame(width: 38, alignment: .leading)
                        Text(item.text)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035)))
                }
            }

            Divider().opacity(0.45)

            VStack(alignment: .leading, spacing: 3) {
                Text(portrait.artist.name.isEmpty ? "关于歌手" : "关于\(portrait.artist.name)")
                    .font(.caption.weight(.semibold))
                Text(portrait.artist.insight)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.green.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(0.25), lineWidth: 1))
        )
    }
}
```

- [ ] **Step 4: Run Swift tests**

Run:

```bash
swift test --package-path desktop/macos --filter 'SongPortrait|nativeStationIssue'
```

Expected: pass.

---

### Task 5: Full Verification and Local Restart

**Files:**
- No source changes.

- [ ] **Step 1: Run all Go tests**

Run:

```bash
go test ./...
```

Expected: all packages pass.

- [ ] **Step 2: Run all Swift tests**

Run:

```bash
swift test --package-path desktop/macos
```

Expected: all Swift tests pass.

- [ ] **Step 3: Restart local app stack**

Because old `/Applications/PrivateRadioWidget.app` services may still occupy ports, inspect listeners first:

```bash
lsof -nP -iTCP:8080 -sTCP:LISTEN
lsof -nP -iTCP:8787 -sTCP:LISTEN
```

If listeners are old `/Applications/PrivateRadioWidget.app` binaries, stop those PIDs before launching the dist build.

Then run:

```bash
./script/build_and_run.sh --verify
```

Expected: script exits 0.

- [ ] **Step 4: Verify health and process ownership**

Run:

```bash
curl -sS --max-time 5 'http://127.0.0.1:8080/v1/health'
curl -sS --max-time 5 'http://127.0.0.1:8787/v1/local/health'
ps -axo pid,ppid,lstart,command | rg 'PrivateRadioWidget|private-radio-agent|private-radio-core|go run ./cmd/(agent|core)'
```

Expected:

```json
{"status":"ok"}
{"status":"ok"}
```

The process list should show the current `dist/PrivateRadioWidget.app` and child `go run ./cmd/core` / `go run ./cmd/agent`.

---

## Self-Review

- Spec coverage: The plan covers backend structured contract, Kimi JSON parsing, Swift decoding, lower-panel UI replacement, fallback behavior, streaming preservation, and verification.
- Placeholder scan: No `TBD`, `TODO`, or unspecified implementation steps remain.
- Type consistency: The plan consistently uses `songPortrait` in Go and `SongPortrait` in Swift, with `accent`, `headline`, `observations`, and `artist`.
