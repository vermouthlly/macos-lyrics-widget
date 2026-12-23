package agent

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAgentPlayerAPI(t *testing.T) {
	controller := &coreMusicController{state: playerStateResponse{
		AppRunning:  true,
		PlayerState: "playing",
		CurrentTrack: &resolvedTrack{
			Title:        "Ambient Compile",
			Artist:       "Signal Harbor",
			PersistentID: "ABC123",
			DurationMS:   214000,
		},
		PositionMS:             42500,
		AutomationAvailable:    true,
		AccessibilityAvailable: true,
	}}
	server := NewServer(Config{RootDir: t.TempDir(), Controller: controller}, coreSampler{})

	health := performAgentRequest(t, server.Handler(), http.MethodGet, "/v1/local/health", nil)
	if health.Code != http.StatusOK {
		t.Fatalf("expected healthy agent, got %d", health.Code)
	}

	manualLyrics := performAgentRequest(t, server.Handler(), http.MethodPost, "/v1/local/lyrics/cache", map[string]any{
		"title":           "Manual Song",
		"artist":          "Manual Artist",
		"album":           "Manual Album",
		"durationSeconds": 180,
		"candidate": map[string]any{
			"source":     "netease",
			"searchMode": "synced",
			"track":      map[string]any{"title": "Matched Song", "artist": "Matched Artist"},
			"lines":      []map[string]any{{"timeMs": 1_000, "text": "manual line"}},
		},
	})
	if manualLyrics.Code != http.StatusOK {
		t.Fatalf("expected manual lyrics cache write, got %d: %s", manualLyrics.Code, manualLyrics.Body.String())
	}
	cachedLyrics := performAgentRequest(t, server.Handler(), http.MethodGet, "/v1/local/lyrics?title=Manual%20Song&artist=Manual%20Artist&album=Manual%20Album&duration=180", nil)
	var lyrics lyricsResponse
	if err := json.Unmarshal(cachedLyrics.Body.Bytes(), &lyrics); err != nil {
		t.Fatalf("decode cached manual lyrics: %v", err)
	}
	if lyrics.Source != "cache" || len(lyrics.Lines) != 1 || lyrics.Lines[0].Text != "manual line" {
		t.Fatalf("expected manual lyrics from cache, got %+v", lyrics)
	}

	stateResponse := performAgentRequest(t, server.Handler(), http.MethodGet, "/v1/local/player/state", nil)
	var state playerStateResponse
	if err := json.Unmarshal(stateResponse.Body.Bytes(), &state); err != nil {
		t.Fatalf("decode player state: %v", err)
	}
	if state.CurrentTrack == nil || state.CurrentTrack.PersistentID != "ABC123" || state.PositionMS != 42500 {
		t.Fatalf("unexpected player state: %+v", state)
	}

	play := performAgentRequest(t, server.Handler(), http.MethodPost, "/v1/local/player/play", map[string]any{"persistentId": "NEXT456"})
	var playResult playerPlayResponse
	if err := json.Unmarshal(play.Body.Bytes(), &playResult); err != nil {
		t.Fatalf("decode play response: %v", err)
	}
	if playResult.Status != "ok" || controller.playedID != "NEXT456" {
		t.Fatalf("expected persistent-id playback, response=%+v id=%q", playResult, controller.playedID)
	}

	next := performAgentRequest(t, server.Handler(), http.MethodPost, "/v1/local/player/next", map[string]any{})
	if next.Code != http.StatusOK || controller.nextCalls != 1 {
		t.Fatalf("expected next control, status=%d calls=%d", next.Code, controller.nextCalls)
	}
}

type coreSampler struct{}

func (coreSampler) Summary() []DesktopAppSummary { return nil }

func performAgentRequest(t *testing.T, handler http.Handler, method, path string, body any) *httptest.ResponseRecorder {
	t.Helper()
	var payload bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&payload).Encode(body); err != nil {
			t.Fatalf("encode request: %v", err)
		}
	}
	recorder := httptest.NewRecorder()
	request := httptest.NewRequest(method, path, &payload)
	request.Header.Set("Content-Type", "application/json")
	handler.ServeHTTP(recorder, request)
	return recorder
}

type coreMusicController struct {
	state     playerStateResponse
	playedID  string
	nextCalls int
}

func (c *coreMusicController) State() (playerStateResponse, error) { return c.state, nil }
func (c *coreMusicController) Pause() error                        { c.state.PlayerState = "paused"; return nil }
func (c *coreMusicController) Resume() error                       { c.state.PlayerState = "playing"; return nil }
func (c *coreMusicController) Previous() error                     { return nil }
func (c *coreMusicController) Restart() error                      { c.state.PositionMS = 0; return nil }
func (c *coreMusicController) PlayPause() error                    { return nil }
func (c *coreMusicController) Next() error                         { c.nextCalls++; return nil }
func (c *coreMusicController) PlayPersistentID(id string) (*resolvedTrack, error) {
	c.playedID = id
	return &resolvedTrack{PersistentID: id}, nil
}
func (c *coreMusicController) SearchAndPlay(string) (searchPlaybackResult, error) {
	return searchPlaybackResult{}, nil
}
func (c *coreMusicController) Capabilities() controllerCapabilities {
	return controllerCapabilities{AutomationAvailable: true, AccessibilityAvailable: true}
}
