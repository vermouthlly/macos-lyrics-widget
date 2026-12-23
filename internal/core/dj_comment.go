package core

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	defaultMoonshotBaseURL        = "https://api.moonshot.cn/v1"
	defaultMoonshotModel          = "kimi-k3.1-pro-highspeed"
	moonshotMaxTokens             = 1024
	moonshotResponsesMaxToken     = 4096
	moonshotResponsesMaxToolCalls = 1
	moonshotRequestTimeout        = 60 * time.Second
	djCommentSystemPrompt  = "你是一位私人电台 DJ。只输出一段中文歌曲评论，不要标题、列表、解释或引号，语气自然、直接，180 到 260 字。内容只能包含三部分：第一，分析歌手在这首歌里的演唱技巧和情感表达，可具体说明声线、气息、咬字、音区转换、力度、节奏处理或尾音，但不要写歌手履历、代表作、曲风、编曲、乐器、制作或混音；第二，用自己的话概括歌词讲述的内容、叙事视角、核心关系或情绪变化，不要大段引用歌词，无法可靠核实时要明确说明；第三，最后核实歌曲是否来源于动漫或电视剧，有则写明作品名及片头曲、片尾曲、主题曲或插曲用途，没有可靠关联则明确说明未查到。只在核实歌词大意或出处确有需要时联网搜索；不要编造事实，不要涉及电影，也不要使用位置、天气、桌面 App、工作状态、心情、场景或会议信息。"
	djPortraitSystemPrompt = "你是一位私人电台 DJ。只输出一个 JSON 对象，不要 Markdown、标题、解释或代码块。字段必须是 songPortrait。songPortrait 只包含 accent、headline、observations，不要输出 artist。headline 是一句直接概括演唱情感的结论，禁止写模板说明；observations 必须恰好三条，每条有 label 和 text，label 依次是 演唱、歌词、出处。演唱写 80 到 130 字，只分析歌手在这首歌里的演唱技巧和情感表达，可具体说明声线、气息、咬字、音区转换、力度、节奏处理或尾音。歌词写 70 到 120 字，用自己的话概括歌词内容大意、叙事视角、核心关系或情绪变化，不要大段引用歌词，无法可靠核实时要明确说明。出处写 30 到 70 字，放在最后，只核实歌曲是否来源于动漫或电视剧；有则写明作品名以及片头曲、片尾曲、主题曲或插曲用途，没有可靠关联则明确说明未查到。除此之外不要写歌手履历、代表作、曲风、编曲、乐器、制作、混音或电影信息。只在核实歌词大意或出处确有需要时联网搜索；不要编造事实，不要使用位置、天气、桌面 App、工作状态、心情、场景或会议信息。"
)

type DJCommenter interface {
	Generate(ctx context.Context, input djCommentInput) (string, error)
}

type DJCommentStreamer interface {
	Stream(ctx context.Context, input djCommentInput, emit func(string)) (string, error)
}

type DJCommentService struct {
	commenter DJCommenter
	cache     map[string]djCommentResult
	timeout   time.Duration
	mu        sync.Mutex
}

type djCommentResult struct {
	RecommendationText string       `json:"recommendationText"`
	SongPortrait       songPortrait `json:"songPortrait"`
}

type djCommentInput struct {
	CurrentTrack djCommentTrack
	IsPlaying    bool
	PlayerState  string
}

type djCommentTrack struct {
	Title  string
	Artist string
	Album  string
}

func NewDJCommentService(commenter DJCommenter) *DJCommentService {
	if commenter == nil {
		return nil
	}
	return &DJCommentService{
		commenter: commenter,
		cache:     map[string]djCommentResult{},
		timeout:   moonshotRequestTimeout,
	}
}

func NewDJCommentServiceFromEnv() *DJCommentService {
	localEnv := loadLocalMoonshotEnv()
	apiKey := lookupMoonshotEnv("MOONSHOT_API_KEY", localEnv)
	if apiKey == "" {
		return nil
	}
	baseURL := lookupMoonshotEnv("MOONSHOT_BASE_URL", localEnv)
	if baseURL == "" {
		baseURL = defaultMoonshotBaseURL
	}
	model := lookupMoonshotEnv("MOONSHOT_MODEL", localEnv)
	if model == "" {
		model = defaultMoonshotModel
	}
	return NewDJCommentService(&moonshotDJCommenter{
		apiKey:    apiKey,
		baseURL:   strings.TrimRight(baseURL, "/"),
		model:     model,
		maxTokens: moonshotMaxTokens,
		thinking:  moonshotThinkingFromEnv(localEnv),
		webSearch: moonshotWebSearchEnabledByDefault(localEnv),
		client:    &http.Client{Timeout: moonshotRequestTimeout},
	})
}

func lookupMoonshotEnv(key string, localEnv map[string]string) string {
	if value := strings.TrimSpace(os.Getenv(key)); value != "" {
		return value
	}
	return strings.TrimSpace(localEnv[key])
}

func localMoonshotEnvFile() string {
	if explicit := strings.TrimSpace(os.Getenv("PRIVATE_RADIO_ENV_FILE")); explicit != "" {
		return explicit
	}
	home, err := os.UserHomeDir()
	if err != nil || strings.TrimSpace(home) == "" {
		return ""
	}
	return filepath.Join(home, ".config", "private-radio", "env")
}

func loadLocalMoonshotEnv() map[string]string {
	path := localMoonshotEnvFile()
	if path == "" {
		return nil
	}
	file, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer file.Close()

	values := make(map[string]string)
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if strings.HasPrefix(line, "export ") {
			line = strings.TrimSpace(strings.TrimPrefix(line, "export "))
		}
		key, rawValue, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		key = strings.TrimSpace(key)
		value := strings.TrimSpace(rawValue)
		if len(value) >= 2 {
			if (value[0] == '\'' && value[len(value)-1] == '\'') || (value[0] == '"' && value[len(value)-1] == '"') {
				value = value[1 : len(value)-1]
			}
		}
		if key != "" && value != "" {
			values[key] = value
		}
	}
	return values
}

func (s *DJCommentService) CommentResult(snapshot contextSnapshot, sections []recommendationSection, fallbackText string, fallbackPortrait songPortrait) djCommentResult {
	fallback := djCommentResult{
		RecommendationText: fallbackText,
		SongPortrait:       normalizeSongPortrait(fallbackPortrait, fallbackPortrait),
	}
	if s == nil || s.commenter == nil {
		return fallback
	}
	input := buildDJCommentInput(snapshot, sections)
	key := djCommentCacheKey(input)
	if key != "" {
		s.mu.Lock()
		if cached, ok := s.cache[key]; ok {
			s.mu.Unlock()
			if cached.RecommendationText == "" {
				cached.RecommendationText = fallbackText
			}
			cached.SongPortrait = normalizeSongPortrait(cached.SongPortrait, fallbackPortrait)
			return cached
		}
		s.mu.Unlock()
	}

	ctx, cancel := context.WithTimeout(context.Background(), s.timeout)
	defer cancel()
	comment, err := s.commenter.Generate(ctx, input)
	if err != nil {
		log.Printf("dj comment fallback: %v", err)
		return fallback
	}
	result := parseDJCommentResult(comment, fallbackText, fallbackPortrait)
	if result.RecommendationText == "" || result.RecommendationText == fallbackText {
		snippet := strings.TrimSpace(comment)
		if len([]rune(snippet)) > 160 {
			snippet = string([]rune(snippet)[:160]) + "..."
		}
		log.Printf("dj comment fallback: invalid structured model content: %s", snippet)
		return fallback
	}

	if key != "" {
		s.mu.Lock()
		s.cache[key] = result
		s.mu.Unlock()
	}
	return result
}

func (s *DJCommentService) CommentStream(ctx context.Context, snapshot contextSnapshot, sections []recommendationSection, fallback string, emit func(string)) string {
	if emit == nil {
		emit = func(string) {}
	}
	if s == nil || s.commenter == nil {
		emitText(fallback, emit)
		return fallback
	}
	input := buildDJCommentInput(snapshot, sections)
	key := djCommentCacheKey(input)
	if key != "" {
		s.mu.Lock()
		if cached, ok := s.cache[key]; ok && cached.RecommendationText != "" {
			s.mu.Unlock()
			emitText(cached.RecommendationText, emit)
			return cached.RecommendationText
		}
		s.mu.Unlock()
	}

	streamCtx, cancel := context.WithTimeout(ctx, s.timeout)
	defer cancel()

	var (
		comment string
		err     error
	)
	if streamer, ok := s.commenter.(DJCommentStreamer); ok {
		comment, err = streamer.Stream(streamCtx, input, emit)
	} else {
		comment, err = s.commenter.Generate(streamCtx, input)
		if err == nil {
			emitText(comment, emit)
		}
	}
	if err != nil {
		partial := cleanDJComment(comment)
		if partial != "" {
			log.Printf("dj comment stream partial after error: %v", err)
			if key != "" {
				s.mu.Lock()
				s.cache[key] = djCommentResult{RecommendationText: partial}
				s.mu.Unlock()
			}
			return partial
		}
		log.Printf("dj comment stream fallback: %v", err)
		emitText(fallback, emit)
		return fallback
	}
	comment = cleanDJComment(comment)
	if comment == "" {
		log.Printf("dj comment stream fallback: empty model content for %q by %q", input.CurrentTrack.Title, input.CurrentTrack.Artist)
		emitText(fallback, emit)
		return fallback
	}
	if key != "" {
		s.mu.Lock()
		s.cache[key] = djCommentResult{RecommendationText: comment}
		s.mu.Unlock()
	}
	return comment
}

func emitText(text string, emit func(string)) {
	for _, value := range text {
		emit(string(value))
	}
}

func buildDJCommentInput(snapshot contextSnapshot, _ []recommendationSection) djCommentInput {
	listening := snapshot.ListeningSnapshot
	currentTrack := djCommentTrack{}
	if listening.CurrentTrack != nil {
		currentTrack = djCommentTrack{
			Title:  listening.CurrentTrack.Title,
			Artist: listening.CurrentTrack.Artist,
			Album:  listening.CurrentTrack.Album,
		}
	}

	return djCommentInput{
		CurrentTrack: currentTrack,
		IsPlaying:    listening.IsPlaying,
		PlayerState:  listening.PlayerState,
	}
}

func djCommentCacheKey(input djCommentInput) string {
	parts := []string{
		input.CurrentTrack.Title,
		input.CurrentTrack.Artist,
		input.CurrentTrack.Album,
	}
	return strings.ToLower(strings.Join(parts, "\x00"))
}

func cleanDJComment(value string) string {
	value = strings.TrimSpace(value)
	value = strings.Trim(value, "\"“”")
	value = strings.Join(strings.Fields(value), " ")
	return value
}

func parseDJCommentResult(raw string, fallbackText string, fallbackPortrait songPortrait) djCommentResult {
	fallback := djCommentResult{
		RecommendationText: fallbackText,
		SongPortrait:       normalizeSongPortrait(fallbackPortrait, fallbackPortrait),
	}
	raw = stripJSONCodeFence(raw)
	if raw == "" {
		return fallback
	}

	var result djCommentResult
	if err := unmarshalDJCommentJSON(raw, &result); err != nil {
		return fallback
	}
	if !hasCompleteSongPortrait(result.SongPortrait) {
		return fallback
	}
	result.SongPortrait = normalizeSongPortrait(result.SongPortrait, fallbackPortrait)
	result.RecommendationText = cleanDJComment(result.RecommendationText)
	if result.RecommendationText == "" {
		result.RecommendationText = deriveRecommendationText(result.SongPortrait)
	}
	if result.RecommendationText == "" {
		return fallback
	}
	return result
}

func deriveRecommendationText(portrait songPortrait) string {
	parts := make([]string, 0, len(portrait.Observations))
	for _, observation := range portrait.Observations {
		text := cleanDJComment(observation.Text)
		if text != "" {
			parts = append(parts, text)
		}
	}
	if len(parts) > 0 {
		return strings.Join(parts, " ")
	}
	return cleanDJComment(portrait.Headline)
}

func unmarshalDJCommentJSON(raw string, target *djCommentResult) error {
	if err := json.Unmarshal([]byte(raw), target); err == nil {
		return nil
	}
	if start := strings.Index(raw, "{"); start >= 0 {
		if end := strings.LastIndex(raw, "}"); end > start {
			sliced := raw[start : end+1]
			if err := json.Unmarshal([]byte(sliced), target); err == nil {
				return nil
			}
			// Recover a common trailing missing ']' when observations array closes directly with "}}}.
			if strings.HasSuffix(sliced, "}}}") {
				repaired := sliced[:len(sliced)-2] + "]}}"
				if err := json.Unmarshal([]byte(repaired), target); err == nil {
					return nil
				}
			}
		}
	}
	return errors.New("invalid dj comment json")
}

func stripJSONCodeFence(raw string) string {
	value := strings.TrimSpace(raw)
	if !strings.HasPrefix(value, "```") {
		return value
	}
	value = strings.TrimPrefix(value, "```")
	value = strings.TrimSpace(value)
	if strings.HasPrefix(strings.ToLower(value), "json") {
		value = strings.TrimSpace(value[len("json"):])
	}
	if index := strings.LastIndex(value, "```"); index >= 0 {
		value = value[:index]
	}
	return strings.TrimSpace(value)
}

func normalizeSongPortrait(value songPortrait, fallback songPortrait) songPortrait {
	portrait := songPortrait{
		Accent: compactSongPortraitAccent(value.Accent, fallback.Accent),
		Artist: songPortraitArtist{
			Name:    strings.TrimSpace(value.Artist.Name),
			Insight: cleanDJComment(value.Artist.Insight),
		},
	}

	portrait.Headline = cleanDJComment(value.Headline)
	if portrait.Headline == "" {
		portrait.Headline = cleanDJComment(fallback.Headline)
	}
	if portrait.Headline == "" {
		portrait.Headline = "这首歌的演唱与情感表达正在整理。"
	}

	seenObservationLabels := map[string]bool{}
	appendValidObservation := func(observation songPortraitObservation) {
		if len(portrait.Observations) >= 3 {
			return
		}
		label := strings.TrimSpace(observation.Label)
		text := cleanDJComment(observation.Text)
		if !isSupportedSongPortraitLabel(label) || seenObservationLabels[label] || text == "" {
			return
		}
		seenObservationLabels[label] = true
		portrait.Observations = append(portrait.Observations, songPortraitObservation{Label: label, Text: text})
	}
	for _, observation := range value.Observations {
		appendValidObservation(observation)
	}
	for len(portrait.Observations) < 3 {
		before := len(portrait.Observations)
		for _, observation := range fallback.Observations {
			appendValidObservation(observation)
			if len(portrait.Observations) >= 3 {
				break
			}
		}
		if len(portrait.Observations) == before {
			break
		}
	}
	for _, observation := range []songPortraitObservation{
		{Label: "演唱", Text: "暂未完成对歌手声线、气息、咬字、力度和情绪处理的可靠分析。"},
		{Label: "歌词", Text: "暂未核实到足够可靠的歌词内容，无法准确概括其叙事与情感大意。"},
		{Label: "出处", Text: "暂未核实到这首歌与动漫或电视剧的可靠关联。"},
	} {
		appendValidObservation(observation)
	}

	if portrait.Artist.Name == "" {
		portrait.Artist.Name = strings.TrimSpace(fallback.Artist.Name)
	}
	if portrait.Artist.Name == "" {
		portrait.Artist.Name = "这位歌手"
	}
	if portrait.Artist.Insight == "" {
		portrait.Artist.Insight = cleanDJComment(fallback.Artist.Insight)
	}
	if portrait.Artist.Insight == "" {
		portrait.Artist.Insight = portrait.Artist.Name + " 的演唱技巧和情感表达已合并到点评中。"
	}
	return portrait
}

func isSupportedSongPortraitLabel(label string) bool {
	switch strings.TrimSpace(label) {
	case "演唱", "歌词", "出处":
		return true
	default:
		return false
	}
}

func compactSongPortraitAccent(value string, fallback string) string {
	for _, candidate := range []string{value, fallback} {
		candidate = strings.TrimSpace(candidate)
		if count := len([]rune(candidate)); count > 0 && count <= 2 {
			return candidate
		}
	}
	return "近"
}

func hasCompleteSongPortrait(value songPortrait) bool {
	if cleanDJComment(value.Headline) == "" {
		return false
	}
	labels := map[string]bool{}
	for _, observation := range value.Observations {
		label := strings.TrimSpace(observation.Label)
		if isSupportedSongPortraitLabel(label) && cleanDJComment(observation.Text) != "" {
			labels[label] = true
		}
	}
	return labels["演唱"] && labels["歌词"] && labels["出处"]
}

type moonshotDJCommenter struct {
	apiKey    string
	baseURL   string
	model     string
	maxTokens int
	thinking  *moonshotThinking
	webSearch bool
	client    *http.Client
}

type moonshotChatRequest struct {
	Model          string                  `json:"model"`
	Messages       []moonshotChatMessage   `json:"messages"`
	Thinking       *moonshotThinking       `json:"thinking,omitempty"`
	Temperature    float64                 `json:"temperature,omitempty"`
	MaxTokens      int                     `json:"max_tokens,omitempty"`
	Stream         bool                    `json:"stream,omitempty"`
	ResponseFormat *moonshotResponseFormat `json:"response_format,omitempty"`
}

type moonshotResponseFormat struct {
	Type string `json:"type"`
}

type moonshotThinking struct {
	Type string `json:"type"`
}

type moonshotResponsesRequest struct {
	Model           string                     `json:"model"`
	Instructions    string                     `json:"instructions,omitempty"`
	Input           string                     `json:"input"`
	Tools           []moonshotResponsesTool    `json:"tools,omitempty"`
	MaxToolCalls    int                        `json:"max_tool_calls,omitempty"`
	Reasoning       *moonshotResponsesReasoner `json:"reasoning,omitempty"`
	Text            *moonshotResponsesText     `json:"text,omitempty"`
	MaxOutputTokens int                        `json:"max_output_tokens,omitempty"`
}

type moonshotResponsesText struct {
	Format map[string]any `json:"format"`
}

type moonshotResponsesTool struct {
	Type string `json:"type"`
}

type moonshotResponsesReasoner struct {
	Effort string `json:"effort"`
}

type moonshotResponsesPayload struct {
	Status string `json:"status"`
	Output []struct {
		Type    string `json:"type"`
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	} `json:"output"`
}

type moonshotChatMessage struct {
	Role    string `json:"role"`
	Content string `json:"content"`
}

type moonshotChatResponse struct {
	Choices []struct {
		Message struct {
			Content string `json:"content"`
		} `json:"message"`
	} `json:"choices"`
	RawChoices []moonshotChatChoice `json:"-"`
}

type moonshotChatChoice struct {
	FinishReason string              `json:"finish_reason"`
	Message      moonshotChatMessage `json:"message"`
}

func (r *moonshotChatResponse) UnmarshalJSON(data []byte) error {
	var raw struct {
		Choices []moonshotChatChoice `json:"choices"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	r.RawChoices = raw.Choices
	r.Choices = make([]struct {
		Message struct {
			Content string `json:"content"`
		} `json:"message"`
	}, 0, len(raw.Choices))
	for _, choice := range raw.Choices {
		r.Choices = append(r.Choices, struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		}{
			Message: struct {
				Content string `json:"content"`
			}{Content: choice.Message.Content},
		})
	}
	return nil
}

type moonshotChatStreamResponse struct {
	Choices []struct {
		Delta struct {
			Content string `json:"content"`
		} `json:"delta"`
	} `json:"choices"`
}

func (c *moonshotDJCommenter) Generate(ctx context.Context, input djCommentInput) (string, error) {
	if c == nil || c.client == nil || strings.TrimSpace(c.apiKey) == "" {
		return "", errors.New("moonshot api key missing")
	}
	userPrompt := buildDJPrompt(input)
	if c.shouldUseWebSearch() {
		content, err := c.completeViaResponses(ctx, djPortraitSystemPrompt, userPrompt)
		if err == nil && strings.TrimSpace(content) != "" {
			return content, nil
		}
		if err != nil {
			log.Printf("moonshot responses web_search fallback to chat/completions: %v", err)
		}
	}

	maxTokens := c.maxTokens
	if maxTokens <= 0 {
		maxTokens = moonshotMaxTokens
	}
	payload := moonshotChatRequest{
		Model:          c.model,
		Thinking:       c.thinking,
		MaxTokens:      maxTokens,
		ResponseFormat: &moonshotResponseFormat{Type: "json_object"},
		Messages: []moonshotChatMessage{
			{
				Role:    "system",
				Content: djPortraitSystemPrompt,
			},
			{
				Role:    "user",
				Content: userPrompt,
			},
		},
	}
	return c.completeChat(ctx, payload)
}

func (c *moonshotDJCommenter) completeViaResponses(ctx context.Context, instructions string, userPrompt string) (string, error) {
	maxTokens := c.maxTokens
	if maxTokens < moonshotResponsesMaxToken {
		maxTokens = moonshotResponsesMaxToken
	}
	payload := moonshotResponsesRequest{
		Model:           c.model,
		Instructions:    instructions,
		Input:           userPrompt,
		Tools:           []moonshotResponsesTool{{Type: "web_search"}},
		MaxToolCalls:    moonshotResponsesMaxToolCalls,
		Reasoning:       &moonshotResponsesReasoner{Effort: "low"},
		Text:            &moonshotResponsesText{Format: moonshotSongPortraitJSONSchema()},
		MaxOutputTokens: maxTokens,
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/responses", bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+c.apiKey)

	resp, err := c.client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", formatMoonshotHTTPError(resp)
	}
	var decoded moonshotResponsesPayload
	if err := json.NewDecoder(resp.Body).Decode(&decoded); err != nil {
		return "", err
	}
	text := extractMoonshotResponsesText(decoded)
	if strings.TrimSpace(text) == "" {
		return "", fmt.Errorf("moonshot responses returned empty content (status=%s)", decoded.Status)
	}
	return text, nil
}

func moonshotSongPortraitJSONSchema() map[string]any {
	return map[string]any{
		"type":   "json_schema",
		"name":   "song_portrait_response",
		"strict": true,
		"schema": map[string]any{
			"type": "object",
			"properties": map[string]any{
				"songPortrait": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"accent":   map[string]any{"type": "string"},
						"headline": map[string]any{"type": "string"},
						"observations": map[string]any{
							"type": "array",
							"items": map[string]any{
								"type": "object",
								"properties": map[string]any{
									"label": map[string]any{
										"type": "string",
										"enum": []string{"演唱", "歌词", "出处"},
									},
									"text": map[string]any{"type": "string"},
								},
								"required":             []string{"label", "text"},
								"additionalProperties": false,
							},
						},
					},
					"required":             []string{"accent", "headline", "observations"},
					"additionalProperties": false,
				},
			},
			"required":             []string{"songPortrait"},
			"additionalProperties": false,
		},
	}
}

func extractMoonshotResponsesText(decoded moonshotResponsesPayload) string {
	var builder strings.Builder
	for _, item := range decoded.Output {
		if item.Type != "message" {
			continue
		}
		for _, part := range item.Content {
			if part.Type == "output_text" || part.Type == "text" {
				builder.WriteString(part.Text)
			}
		}
	}
	return strings.TrimSpace(builder.String())
}

func formatMoonshotHTTPError(resp *http.Response) error {
	snippet, _ := io.ReadAll(io.LimitReader(resp.Body, 240))
	msg := strings.TrimSpace(string(snippet))
	if msg == "" {
		return fmt.Errorf("moonshot status %d", resp.StatusCode)
	}
	return fmt.Errorf("moonshot status %d: %s", resp.StatusCode, msg)
}

func (c *moonshotDJCommenter) completeChat(ctx context.Context, payload moonshotChatRequest) (string, error) {
	for attempt := 0; attempt < 3; attempt++ {
		decoded, err := c.doChatCompletion(ctx, payload)
		if err != nil {
			return "", err
		}
		choices := normalizeMoonshotChoices(decoded)
		if len(choices) == 0 {
			return "", errors.New("moonshot response has no choices")
		}
		choice := choices[0]
		if strings.TrimSpace(choice.Message.Content) == "" {
			payload.Messages = append(payload.Messages, moonshotChatMessage{
				Role: "user", Content: "请根据已有信息，按最初要求输出完整点评正文，不要返回空内容。",
			})
			continue
		}
		return choice.Message.Content, nil
	}
	return "", errors.New("moonshot completion attempts exceeded")
}

func (c *moonshotDJCommenter) doChatCompletion(ctx context.Context, payload moonshotChatRequest) (moonshotChatResponse, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return moonshotChatResponse{}, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/chat/completions", bytes.NewReader(body))
	if err != nil {
		return moonshotChatResponse{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+c.apiKey)

	resp, err := c.client.Do(req)
	if err != nil {
		return moonshotChatResponse{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return moonshotChatResponse{}, formatMoonshotHTTPError(resp)
	}
	var decoded moonshotChatResponse
	if err := json.NewDecoder(resp.Body).Decode(&decoded); err != nil {
		return moonshotChatResponse{}, err
	}
	return decoded, nil
}

func (c *moonshotDJCommenter) Stream(ctx context.Context, input djCommentInput, emit func(string)) (string, error) {
	if c == nil || c.client == nil || strings.TrimSpace(c.apiKey) == "" {
		return "", errors.New("moonshot api key missing")
	}
	maxTokens := c.maxTokens
	if maxTokens <= 0 {
		maxTokens = moonshotMaxTokens
	}
	payload := moonshotChatRequest{
		Model:     c.model,
		Thinking:  c.thinking,
		MaxTokens: maxTokens,
		Stream:    true,
		Messages: []moonshotChatMessage{
			{
				Role:    "system",
				Content: djCommentSystemPrompt,
			},
			{
				Role:    "user",
				Content: buildDJPrompt(input),
			},
		},
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/chat/completions", bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "text/event-stream")
	req.Header.Set("Authorization", "Bearer "+c.apiKey)

	resp, err := c.client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", formatMoonshotHTTPError(resp)
	}

	var full strings.Builder
	scanner := bufio.NewScanner(resp.Body)
	scanner.Buffer(make([]byte, 0, 4096), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if !strings.HasPrefix(line, "data:") {
			continue
		}
		data := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		if data == "[DONE]" {
			break
		}
		var decoded moonshotChatStreamResponse
		if err := json.Unmarshal([]byte(data), &decoded); err != nil {
			return full.String(), err
		}
		for _, choice := range decoded.Choices {
			if choice.Delta.Content == "" {
				continue
			}
			full.WriteString(choice.Delta.Content)
			emit(choice.Delta.Content)
		}
	}
	if err := scanner.Err(); err != nil {
		return full.String(), err
	}
	if full.Len() == 0 {
		return "", errors.New("moonshot stream returned empty content")
	}
	return full.String(), nil
}

func (c *moonshotDJCommenter) shouldUseWebSearch() bool {
	return c.webSearch || moonshotWebSearchExplicitlyEnabled()
}

func moonshotThinkingFromEnv(localEnv map[string]string) *moonshotThinking {
	value := lookupMoonshotEnv("MOONSHOT_THINKING", localEnv)
	if value == "" {
		value = "disabled"
	}
	if strings.EqualFold(value, "none") || strings.EqualFold(value, "omit") {
		return nil
	}
	return &moonshotThinking{Type: value}
}

func moonshotWebSearchEnabledByDefault(localEnv map[string]string) bool {
	value := lookupMoonshotEnv("MOONSHOT_WEB_SEARCH", localEnv)
	if value == "" {
		return true
	}
	return value != "0" && !strings.EqualFold(value, "false")
}

func moonshotWebSearchExplicitlyEnabled() bool {
	value := strings.TrimSpace(os.Getenv("MOONSHOT_WEB_SEARCH"))
	return value == "1" || strings.EqualFold(value, "true")
}

func normalizeMoonshotChoices(decoded moonshotChatResponse) []moonshotChatChoice {
	if len(decoded.RawChoices) > 0 {
		return decoded.RawChoices
	}
	choices := make([]moonshotChatChoice, 0, len(decoded.Choices))
	for _, choice := range decoded.Choices {
		choices = append(choices, moonshotChatChoice{
			Message: moonshotChatMessage{
				Role:    "assistant",
				Content: choice.Message.Content,
			},
		})
	}
	return choices
}

func buildDJPrompt(input djCommentInput) string {
	currentTrack := "当前没有明确歌曲"
	if input.CurrentTrack.Title != "" || input.CurrentTrack.Artist != "" {
		currentTrack = fmt.Sprintf("%s - %s", defaultString(input.CurrentTrack.Title, "未知歌曲"), defaultString(input.CurrentTrack.Artist, "未知艺人"))
		if input.CurrentTrack.Album != "" {
			currentTrack += "（" + input.CurrentTrack.Album + "）"
		}
	}
	return fmt.Sprintf(
		"当前曲目：%s\n播放状态：%s\n点评只能包含三部分：一是歌手在这首歌里的演唱技巧与情感表达；二是歌词内容大意、叙事视角与情绪变化；三是歌曲是否来源于动漫或电视剧，有则写明作品名与片头曲、片尾曲、主题曲或插曲用途。不要写歌手履历、代表作、曲风、编曲、乐器、制作、混音或电影信息。只在核实歌词大意或出处确有需要时联网搜索，不要编造，也不要大段引用歌词。不要使用位置、天气、桌面 App、工作状态、心情、场景或会议信息。",
		currentTrack,
		playerStateText(input),
	)
}

func playerStateText(input djCommentInput) string {
	if input.IsPlaying {
		return "正在播放"
	}
	if input.PlayerState != "" {
		return input.PlayerState
	}
	return "未播放"
}
