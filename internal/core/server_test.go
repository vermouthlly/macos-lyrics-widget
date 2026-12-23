package core

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestContextResolutionKeepsCoreSignals(t *testing.T) {
	snapshot := resolveContext(contextResolveRequest{
		CalendarLoad: "meeting_soon",
		DesktopSummary: []desktopAppSummary{
			{AppName: "Xcode", DwellSeconds: 1800},
		},
		ListeningSnapshot: listeningSnapshot{
			PlayerState:  "paused",
			CurrentTrack: &listeningTrackInfo{Title: "I Know You're Hurting.", Artist: "RAYE"},
		},
	})

	if len(snapshot.SceneLabels) == 0 || len(snapshot.MoodHints) == 0 || snapshot.RecentMeeting.Title == "" {
		t.Fatalf("expected resolved scene signals, got %+v", snapshot)
	}
	if len(snapshot.TasteAnchors) == 0 || !strings.Contains(snapshot.TasteAnchors[0], "RAYE") {
		t.Fatalf("expected current track taste anchor, got %+v", snapshot.TasteAnchors)
	}
}

func TestKimiStructuredCommentPrompt(t *testing.T) {
	var captured moonshotChatRequest
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if err := json.NewDecoder(r.Body).Decode(&captured); err != nil {
			t.Fatalf("decode Kimi request: %v", err)
		}
		writeJSON(w, map[string]any{"choices": []map[string]any{{"message": map[string]any{"content": `{
			"songPortrait":{
				"accent":"近",
				"headline":"克制气息与递进力度呈现出由犹疑转向坚定的情感。",
				"observations":[
					{"label":"演唱","text":"The Kid LAROI 以略带颗粒感的声线和克制气息推进主歌，副歌提高力度，尾音略微收紧，表达由犹疑转向坚定的情绪。"},
					{"label":"歌词","text":"歌词讲述在一段出现裂痕的关系中，叙述者从自我怀疑逐渐转向确认自身选择，核心情绪是失落后的清醒。"},
					{"label":"出处","text":"暂未查到这首歌来源于动漫或电视剧的可靠关联。"}
				]
			}
		}`}}}})
	}))
	defer upstream.Close()

	commenter := &moonshotDJCommenter{
		apiKey:    "test-key",
		baseURL:   upstream.URL,
		model:     defaultMoonshotModel,
		maxTokens: moonshotMaxTokens,
		thinking:  &moonshotThinking{Type: "disabled"},
		client:    upstream.Client(),
	}
	raw, err := commenter.Generate(context.Background(), djCommentInput{
		CurrentTrack: djCommentTrack{Title: "A PERFECT WORLD", Artist: "The Kid LAROI", Album: "The First Time"},
		IsPlaying:    true,
	})
	if err != nil {
		t.Fatalf("generate comment: %v", err)
	}
	result := parseDJCommentResult(raw, "fallback", songPortrait{})
	if result.RecommendationText == "fallback" || result.RecommendationText == "" || len(result.SongPortrait.Observations) != 3 {
		t.Fatalf("expected complete structured comment with derived recommendationText, got %+v", result)
	}
	if !strings.Contains(result.RecommendationText, "The Kid LAROI") {
		t.Fatalf("expected recommendationText derived from songPortrait observations, got %q", result.RecommendationText)
	}

	if len(captured.Messages) != 2 {
		t.Fatalf("expected system and user prompts, got %+v", captured.Messages)
	}
	if captured.ResponseFormat == nil || captured.ResponseFormat.Type != "json_object" {
		t.Fatalf("expected JSON output mode, got %+v", captured.ResponseFormat)
	}
	systemPrompt := captured.Messages[0].Content
	userPrompt := captured.Messages[1].Content
	for _, expected := range []string{
		"songPortrait 只包含 accent、headline、observations",
		"label 依次是 演唱、歌词、出处",
		"演唱技巧和情感表达",
		"歌词内容大意、叙事视角、核心关系或情绪变化",
		"不要大段引用歌词",
		"是否来源于动漫或电视剧",
		"不要写歌手履历、代表作、曲风、编曲、乐器、制作、混音或电影信息",
	} {
		if !strings.Contains(systemPrompt, expected) {
			t.Fatalf("system prompt missing %q: %s", expected, systemPrompt)
		}
	}
	for _, forbidden := range []string{"天气：", "当前位置", "桌面 App：", "最近会议："} {
		if strings.Contains(userPrompt, forbidden) {
			t.Fatalf("user prompt contains removed context %q: %s", forbidden, userPrompt)
		}
	}
}

func TestKimiWebSearchUsesResponsesAPIAndFallsBackToChat(t *testing.T) {
	t.Run("responses_web_search", func(t *testing.T) {
		var capturedPath string
		var captured moonshotResponsesRequest
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			capturedPath = r.URL.Path
			if err := json.NewDecoder(r.Body).Decode(&captured); err != nil {
				t.Error(err)
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			writeJSON(w, map[string]any{
				"status": "completed",
				"output": []map[string]any{
					{"type": "web_search_call"},
					{
						"type": "message",
						"content": []map[string]any{
							{"type": "output_text", "text": "verified comment"},
						},
					},
				},
			})
		}))
		defer upstream.Close()

		commenter := &moonshotDJCommenter{
			apiKey: "test-key", baseURL: upstream.URL, model: defaultMoonshotModel,
			thinking: &moonshotThinking{Type: "disabled"}, webSearch: true, client: upstream.Client(),
		}
		comment, err := commenter.Generate(context.Background(), djCommentInput{CurrentTrack: djCommentTrack{Title: "test song"}})
		if err != nil || comment != "verified comment" {
			t.Fatalf("responses web_search failed: comment=%q, err=%v", comment, err)
		}
		if capturedPath != "/responses" {
			t.Fatalf("expected /responses endpoint, got %q", capturedPath)
		}
		if captured.Model != "kimi-k3.1-pro-highspeed" {
			t.Fatalf("expected highspeed model, got %q", captured.Model)
		}
		if len(captured.Tools) != 1 || captured.Tools[0].Type != "web_search" {
			t.Fatalf("expected web_search tool, got %+v", captured.Tools)
		}
		if captured.MaxToolCalls != 1 {
			t.Fatalf("expected max_tool_calls=1, got %d", captured.MaxToolCalls)
		}
		if captured.Reasoning == nil || captured.Reasoning.Effort != "low" {
			t.Fatalf("expected low reasoning effort, got %+v", captured.Reasoning)
		}
		if captured.Text == nil || captured.Text.Format["type"] != "json_schema" {
			t.Fatalf("expected strict json_schema format, got %+v", captured.Text)
		}
		schema, _ := captured.Text.Format["schema"].(map[string]any)
		props, _ := schema["properties"].(map[string]any)
		if _, hasRec := props["recommendationText"]; hasRec {
			t.Fatalf("expected recommendationText removed from schema properties, got %+v", props)
		}
	})

	t.Run("fallback_to_chat_completions", func(t *testing.T) {
		var paths []string
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			paths = append(paths, r.URL.Path)
			if r.URL.Path == "/responses" {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			var raw map[string]any
			if err := json.NewDecoder(r.Body).Decode(&raw); err != nil {
				t.Error(err)
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			if _, hasTools := raw["tools"]; hasTools {
				t.Errorf("fallback chat/completions must not send deprecated builtin_function tools: %+v", raw["tools"])
			}
			writeJSON(w, map[string]any{"choices": []map[string]any{{"finish_reason": "stop", "message": map[string]any{"role": "assistant", "content": "chat fallback comment"}}}})
		}))
		defer upstream.Close()

		commenter := &moonshotDJCommenter{
			apiKey: "test-key", baseURL: upstream.URL, model: defaultMoonshotModel,
			thinking: &moonshotThinking{Type: "disabled"}, webSearch: true, client: upstream.Client(),
		}
		comment, err := commenter.Generate(context.Background(), djCommentInput{CurrentTrack: djCommentTrack{Title: "test song"}})
		if err != nil || comment != "chat fallback comment" {
			t.Fatalf("fallback failed: comment=%q, err=%v", comment, err)
		}
		if len(paths) != 2 || paths[0] != "/responses" || paths[1] != "/chat/completions" {
			t.Fatalf("unexpected request sequence: %v", paths)
		}
	})
}

func TestKimiEmptyCompletionRetry(t *testing.T) {
	for _, alwaysEmpty := range []bool{false, true} {
		t.Run(map[bool]string{false: "recovers", true: "bounded"}[alwaysEmpty], func(t *testing.T) {
			requests := 0
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var request moonshotChatRequest
				json.NewDecoder(r.Body).Decode(&request)
				requests++
				if requests > 1 && request.Messages[len(request.Messages)-1].Role != "user" {
					t.Error("empty completion must request final content with a user follow-up")
				}
				content := ""
				if !alwaysEmpty && requests > 1 {
					content = "recovered comment"
				}
				writeJSON(w, map[string]any{"choices": []map[string]any{{"finish_reason": "stop", "message": map[string]any{"role": "assistant", "content": content}}}})
			}))
			defer upstream.Close()
			commenter := &moonshotDJCommenter{apiKey: "test-key", baseURL: upstream.URL, model: defaultMoonshotModel, client: upstream.Client()}
			comment, err := commenter.Generate(context.Background(), djCommentInput{})
			if alwaysEmpty {
				if err == nil || requests != 3 {
					t.Fatalf("expected bounded failure, requests=%d, err=%v", requests, err)
				}
			} else if err != nil || comment != "recovered comment" || requests != 2 {
				t.Fatalf("expected recovery, comment=%q, requests=%d, err=%v", comment, requests, err)
			}
		})
	}
}

func TestRadioSessionSyncAndStream(t *testing.T) {
	commenter := &coreDJCommenter{
		response: `{
			"recommendationText":"这首歌的演唱技巧、情感、歌词大意和动漫电视剧出处都已整理好。",
			"songPortrait":{
				"accent":"近",
				"headline":"清晰咬字和递进力度表达出克制后的释然。",
				"observations":[
					{"label":"演唱","text":"歌手以清晰咬字和递进力度表达克制后的释然。"},
					{"label":"歌词","text":"歌词讲述叙述者走出关系困境并重新认识自己。"},
					{"label":"出处","text":"未查到动漫或电视剧关联。"}
				]
			}
		}`,
		chunks: []string{"这首歌", "值得听。"},
	}
	server := NewServer(Config{DJCommenter: commenter})
	contextPayload := map[string]any{"listeningSnapshot": map[string]any{
		"isPlaying":    true,
		"currentTrack": map[string]any{"title": "These Walls", "artist": "Dua Lipa"},
	}}

	syncResponse := performCoreRequest(t, server.Handler(), http.MethodPost, "/v1/radio/sessions", map[string]any{"contextSnapshot": contextPayload})
	var syncSession radioSessionResponse
	if err := json.Unmarshal(syncResponse.Body.Bytes(), &syncSession); err != nil {
		t.Fatalf("decode sync session: %v", err)
	}
	if syncSession.StationIssue.RecommendationText == "" || len(syncSession.StationIssue.SongPortrait.Observations) != 3 {
		t.Fatalf("expected structured station issue, got %+v", syncSession.StationIssue)
	}

	createStream := performCoreRequest(t, server.Handler(), http.MethodPost, "/v1/radio/sessions", map[string]any{
		"streamComment": true,
		"contextSnapshot": map[string]any{"listeningSnapshot": map[string]any{
			"isPlaying":    true,
			"currentTrack": map[string]any{"title": "Stream Song", "artist": "Stream Artist"},
		}},
	})
	var streamSession radioSessionResponse
	if err := json.Unmarshal(createStream.Body.Bytes(), &streamSession); err != nil {
		t.Fatalf("decode stream session: %v", err)
	}
	stream := performCoreRequest(t, server.Handler(), http.MethodPost, "/v1/radio/sessions/"+streamSession.SessionID+"/dj-comment/stream", nil)
	if stream.Code != http.StatusOK || !strings.Contains(stream.Header().Get("Content-Type"), "text/event-stream") {
		t.Fatalf("expected SSE response, status=%d content-type=%q", stream.Code, stream.Header().Get("Content-Type"))
	}
	for _, expected := range []string{`"delta":"这首歌"`, `"delta":"值得听。"`, "event: done"} {
		if !strings.Contains(stream.Body.String(), expected) {
			t.Fatalf("stream missing %q: %s", expected, stream.Body.String())
		}
	}
}

func TestDJCommentServiceEnvResolution(t *testing.T) {
	tempDir := t.TempDir()
	missingFile := filepath.Join(tempDir, "missing.env")
	t.Setenv("MOONSHOT_API_KEY", "")
	t.Setenv("PRIVATE_RADIO_ENV_FILE", missingFile)

	if service := NewDJCommentServiceFromEnv(); service != nil {
		t.Fatalf("expected nil service when neither env nor local env file provides key")
	}

	envFile := filepath.Join(tempDir, "env")
	if err := os.WriteFile(envFile, []byte("# local key\nexport MOONSHOT_API_KEY='file-secret-key'\nMOONSHOT_MODEL=custom-model\n"), 0o600); err != nil {
		t.Fatalf("write env file: %v", err)
	}
	t.Setenv("PRIVATE_RADIO_ENV_FILE", envFile)

	service := NewDJCommentServiceFromEnv()
	if service == nil {
		t.Fatalf("expected service loaded from local env file")
	}
	commenter, ok := service.commenter.(*moonshotDJCommenter)
	if !ok || commenter.apiKey != "file-secret-key" || commenter.model != "custom-model" {
		t.Fatalf("unexpected commenter from local env file: %+v", service.commenter)
	}

	t.Setenv("MOONSHOT_API_KEY", "process-env-key")
	service = NewDJCommentServiceFromEnv()
	commenter = service.commenter.(*moonshotDJCommenter)
	if commenter.apiKey != "process-env-key" {
		t.Fatalf("expected process env to override file, got %q", commenter.apiKey)
	}
}

func TestCoreCORSBlocksNonLocalOrigin(t *testing.T) {
	server := NewServer(Config{})

	req := httptest.NewRequest(http.MethodGet, "/v1/health", nil)
	req.Header.Set("Origin", "https://evil.example")
	rec := httptest.NewRecorder()
	server.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for non-local origin, got %d", rec.Code)
	}
	if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "" {
		t.Fatalf("expected no ACAO header for non-local origin, got %q", got)
	}

	localReq := httptest.NewRequest(http.MethodGet, "/v1/health", nil)
	localReq.Header.Set("Origin", "http://127.0.0.1:3000")
	localRec := httptest.NewRecorder()
	server.Handler().ServeHTTP(localRec, localReq)
	if localRec.Code != http.StatusOK || localRec.Header().Get("Access-Control-Allow-Origin") != "http://127.0.0.1:3000" {
		t.Fatalf("expected local origin allowed, code=%d acao=%q", localRec.Code, localRec.Header().Get("Access-Control-Allow-Origin"))
	}
}

func performCoreRequest(t *testing.T, handler http.Handler, method, path string, body any) *httptest.ResponseRecorder {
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

type coreDJCommenter struct {
	response string
	chunks   []string
}

func (c *coreDJCommenter) Generate(context.Context, djCommentInput) (string, error) {
	return c.response, nil
}

func (c *coreDJCommenter) Stream(_ context.Context, _ djCommentInput, emit func(string)) (string, error) {
	var full strings.Builder
	for _, chunk := range c.chunks {
		full.WriteString(chunk)
		emit(chunk)
	}
	return full.String(), nil
}
