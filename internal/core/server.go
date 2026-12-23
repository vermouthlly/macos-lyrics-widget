package core

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type Server struct {
	mux        *http.ServeMux
	sessions   map[string]radioSession
	nextID     atomic.Uint64
	mu         sync.Mutex
	djComments *DJCommentService
}

type Config struct {
	DJCommenter DJCommenter
}

type contextResolveRequest struct {
	DesktopSummary    []desktopAppSummary `json:"desktopSummary"`
	CalendarLoad      string              `json:"calendarLoad"`
	ListeningSnapshot listeningSnapshot   `json:"listeningSnapshot"`
}

type desktopAppSummary struct {
	AppName       string  `json:"appName"`
	BundleID      string  `json:"bundleId,omitempty"`
	DwellSeconds  int     `json:"dwellSeconds"`
	Frontmost     bool    `json:"frontmost,omitempty"`
	CPUPercent    float64 `json:"cpuPercent,omitempty"`
	MemoryBytes   int64   `json:"memoryBytes,omitempty"`
	ActivityScore float64 `json:"activityScore,omitempty"`
}

type listeningSnapshot struct {
	AppRunning   bool                `json:"appRunning"`
	IsPlaying    bool                `json:"isPlaying"`
	PlayerState  string              `json:"playerState,omitempty"`
	Summary      string              `json:"summary,omitempty"`
	Detail       string              `json:"detail,omitempty"`
	CurrentTrack *listeningTrackInfo `json:"currentTrack,omitempty"`
}

type listeningTrackInfo struct {
	Title  string `json:"title"`
	Artist string `json:"artist"`
	Album  string `json:"album,omitempty"`
}

type contextSnapshot struct {
	SceneLabels       []string            `json:"sceneLabels"`
	MoodHints         []string            `json:"moodHints,omitempty"`
	CalendarLoad      string              `json:"calendarLoad,omitempty"`
	DesktopApps       []desktopAppSummary `json:"desktopSummary,omitempty"`
	TasteAnchors      []string            `json:"tasteAnchors"`
	RecentMeeting     meetingSummary      `json:"recentMeeting"`
	ListeningSnapshot listeningSnapshot   `json:"listeningSnapshot"`
}

type meetingSummary struct {
	Title        string `json:"title"`
	RelativeTime string `json:"relativeTime"`
	Source       string `json:"source"`
}

type radioSession struct {
	ID             string
	ConversationID string
	CurrentScene   []string
	TasteAnchors   []string
	LastIssue      stationIssue
	Context        contextSnapshot
}

type radioSessionRequest struct {
	ContextSnapshot contextSnapshot `json:"contextSnapshot"`
	StreamComment   bool            `json:"streamComment,omitempty"`
}

type radioSessionResponse struct {
	SessionID      string       `json:"sessionId"`
	ConversationID string       `json:"conversationId"`
	CurrentScene   []string     `json:"currentScene"`
	StationIssue   stationIssue `json:"stationIssue"`
}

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

type recommendationSection struct {
	Title string               `json:"title"`
	Tone  string               `json:"tone"`
	Songs []recommendationSong `json:"songs"`
}

type recommendationSong struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	Artist     string `json:"artist"`
	Album      string `json:"album,omitempty"`
	Artwork    string `json:"artwork"`
	Reason     string `json:"reason"`
	SourceType string `json:"sourceType"`
}

func NewServer(configs ...Config) *Server {
	config := Config{}
	if len(configs) > 0 {
		config = configs[0]
	}
	djComments := NewDJCommentServiceFromEnv()
	if config.DJCommenter != nil {
		djComments = NewDJCommentService(config.DJCommenter)
	}

	s := &Server{
		mux:        http.NewServeMux(),
		sessions:   make(map[string]radioSession),
		djComments: djComments,
	}

	s.routes()
	return s
}

func (s *Server) Handler() http.Handler {
	return withCORS(s.mux)
}

func (s *Server) routes() {
	s.mux.HandleFunc("/v1/health", s.handleHealth)
	s.mux.HandleFunc("/v1/context/resolve", s.handleContextResolve)
	s.mux.HandleFunc("/v1/radio/sessions", s.handleCreateSession)
	s.mux.HandleFunc("/v1/radio/sessions/", s.handleSessionSubroutes)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, map[string]any{"status": "ok"})
}

func (s *Server) handleContextResolve(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req contextResolveRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	writeJSON(w, resolveContext(req))
}

func (s *Server) handleCreateSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req radioSessionRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	id := fmt.Sprintf("radio_%d", s.nextID.Add(1))
	conversationID := fmt.Sprintf("conv_%d", time.Now().UnixNano())
	scene := req.ContextSnapshot.SceneLabels
	if len(scene) == 0 {
		scene = []string{"此刻电台"}
	}

	var issue stationIssue
	if req.StreamComment {
		issue = buildStationIssueBase(req.ContextSnapshot)
	} else {
		issue = s.buildStationIssue(req.ContextSnapshot)
	}
	session := radioSession{
		ID:             id,
		ConversationID: conversationID,
		CurrentScene:   scene,
		TasteAnchors:   req.ContextSnapshot.TasteAnchors,
		LastIssue:      issue,
		Context:        req.ContextSnapshot,
	}

	s.mu.Lock()
	s.sessions[id] = session
	s.mu.Unlock()

	writeJSON(w, radioSessionResponse{
		SessionID:      id,
		ConversationID: conversationID,
		CurrentScene:   scene,
		StationIssue:   issue,
	})
}

func (s *Server) handleSessionSubroutes(w http.ResponseWriter, r *http.Request) {
	if strings.HasSuffix(r.URL.Path, "/dj-comment/stream") && r.Method == http.MethodPost {
		sessionID := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/v1/radio/sessions/"), "/dj-comment/stream")
		s.handleDJCommentStream(w, r, sessionID)
		return
	}

	http.NotFound(w, r)
}

func (s *Server) handleDJCommentStream(w http.ResponseWriter, r *http.Request, sessionID string) {
	s.mu.Lock()
	session, ok := s.sessions[sessionID]
	s.mu.Unlock()
	if !ok {
		http.NotFound(w, r)
		return
	}

	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	writeStreamEvent := func(event string, payload any) {
		if event != "" {
			fmt.Fprintf(w, "event: %s\n", event)
		}
		data, err := json.Marshal(payload)
		if err != nil {
			return
		}
		fmt.Fprintf(w, "data: %s\n\n", data)
		flusher.Flush()
	}

	fallback := session.LastIssue.RecommendationText
	comment := fallback
	emit := func(delta string) {
		writeStreamEvent("", map[string]string{"delta": delta})
	}
	if s.djComments != nil {
		comment = s.djComments.CommentStream(r.Context(), session.Context, session.LastIssue.Sections, fallback, emit)
	} else {
		emitText(fallback, emit)
	}

	session.LastIssue.RecommendationText = comment
	s.mu.Lock()
	s.sessions[sessionID] = session
	s.mu.Unlock()

	writeStreamEvent("done", map[string]string{"text": comment})
}

func resolveContext(req contextResolveRequest) contextSnapshot {
	sceneLabels := make([]string, 0, 4)
	if len(req.DesktopSummary) > 0 {
		topApp := req.DesktopSummary[0]
		switch topApp.AppName {
		case "Android Studio":
			sceneLabels = append(sceneLabels, "编码中")
		case "飞书":
			sceneLabels = append(sceneLabels, "沟通密集")
		default:
			sceneLabels = append(sceneLabels, "专注中")
		}
	}

	if req.CalendarLoad == "meeting_soon" {
		sceneLabels = append(sceneLabels, "会前缓冲")
	}
	if len(sceneLabels) == 0 {
		sceneLabels = append(sceneLabels, "此刻电台")
	}

	return contextSnapshot{
		SceneLabels:       sceneLabels,
		MoodHints:         resolveMoodHints(req, sceneLabels),
		CalendarLoad:      req.CalendarLoad,
		DesktopApps:       req.DesktopSummary,
		TasteAnchors:      defaultTasteAnchors(sceneLabels, req.ListeningSnapshot),
		RecentMeeting:     resolveRecentMeeting(req),
		ListeningSnapshot: req.ListeningSnapshot,
	}
}

func resolveMoodHints(req contextResolveRequest, sceneLabels []string) []string {
	if req.ListeningSnapshot.IsPlaying && req.ListeningSnapshot.CurrentTrack != nil {
		return []string{"已经进入节奏，适合顺着听感继续推"}
	}
	if req.ListeningSnapshot.CurrentTrack != nil {
		return []string{"有当前曲目作为听感锚点"}
	}
	if contains(sceneLabels, "会前缓冲") {
		return []string{"轻微紧绷，但可控"}
	}
	if contains(sceneLabels, "编码中") {
		return []string{"平稳推进"}
	}
	return []string{"稳定切换"}
}

func resolveRecentMeeting(req contextResolveRequest) meetingSummary {
	if req.CalendarLoad == "meeting_soon" {
		return meetingSummary{
			Title:        "飞书项目同步",
			RelativeTime: "12 分钟后",
			Source:       "feishu",
		}
	}
	return meetingSummary{
		Title:        "今天还没有会议打断你",
		RelativeTime: "工作块持续中",
		Source:       "feishu",
	}
}

func defaultTasteAnchors(scene []string, listening listeningSnapshot) []string {
	if listening.CurrentTrack != nil && listening.CurrentTrack.Artist != "" {
		return []string{
			listening.CurrentTrack.Artist + " 的细腻质感",
			"延续当前播放的情绪曲线",
			"顺着耳朵继续往前走",
		}
	}
	if contains(scene, "编码中") {
		return []string{"电子氛围", "中低人声", "稳定律动"}
	}
	return []string{"熟悉感", "平滑推进", "低打扰"}
}

func (s *Server) buildStationIssue(snapshot contextSnapshot) stationIssue {
	issue := buildStationIssueBase(snapshot)
	if s.djComments != nil {
		result := s.djComments.CommentResult(snapshot, issue.Sections, issue.RecommendationText, issue.SongPortrait)
		issue.RecommendationText = result.RecommendationText
		issue.SongPortrait = result.SongPortrait
	}
	return issue
}

func buildStationIssueBase(snapshot contextSnapshot) stationIssue {
	listening := snapshot.ListeningSnapshot
	heroTitle := "此刻的私人音乐电台"
	dek := "我把当前歌曲和你的长期口味压成一份小小的电台刊，给你一个可以直接拿去听的方向。"
	editorNote := editorialNote(snapshot)
	heroArtwork := sectionArt("hero-night")

	if listening.IsPlaying && listening.CurrentTrack != nil {
		artist := defaultString(listening.CurrentTrack.Artist, "这位歌手")
		trackTitle := defaultString(listening.CurrentTrack.Title, "当前这首歌")
		heroTitle = artist + " 之后，往前再走一点"
		dek = fmt.Sprintf("你现在在听《%s》，我沿着它的空气感和情绪曲线，整理出今晚这一刊。", trackTitle)
	}

	sections := []recommendationSection{
		buildContinuationSection(snapshot),
		buildSceneSection(snapshot),
		buildDiscoverySection(snapshot),
	}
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
}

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
		headline = fmt.Sprintf("《%s》的演唱与情感表达暂未分析完成。", title)
	}

	return songPortrait{
		Accent:   "近",
		Headline: headline,
		Observations: []songPortraitObservation{
			{Label: "演唱", Text: fmt.Sprintf("暂未完成对 %s 在《%s》中声线、气息、咬字、力度和情绪处理的可靠分析。", artist, title)},
			{Label: "歌词", Text: "暂未核实到足够可靠的歌词内容，无法准确概括其叙事与情感大意。"},
			{Label: "出处", Text: "暂未核实到这首歌与动漫或电视剧的可靠关联。"},
		},
		Artist: songPortraitArtist{
			Name:    artist,
			Insight: fmt.Sprintf("%s 的演唱技巧和情感表达已合并到点评中。", artist),
		},
	}
}

func firstSentence(value string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		return ""
	}

	runes := []rune(value)
	for index, char := range runes {
		if char == '。' || char == '！' || char == '？' {
			return headlineWithLimit(runes[:index+1])
		}
	}
	for index, char := range runes {
		if char == '.' || char == '!' || char == '?' {
			return headlineWithLimit(runes[:index+1])
		}
	}
	return headlineWithLimit(append(runes, '。'))
}

func headlineWithLimit(runes []rune) string {
	const maxHeadlineRunes = 80
	if len(runes) <= maxHeadlineRunes {
		return strings.TrimSpace(string(runes))
	}
	return strings.TrimSpace(string(runes[:maxHeadlineRunes])) + "。"
}

func recommendationText(snapshot contextSnapshot) string {
	listening := snapshot.ListeningSnapshot
	if listening.CurrentTrack != nil {
		artist := defaultString(listening.CurrentTrack.Artist, "当前艺人")
		title := defaultString(listening.CurrentTrack.Title, "当前歌曲")
		trackLead := fmt.Sprintf("%s《%s》", artist, title)
		if listening.IsPlaying {
			trackLead = fmt.Sprintf("你正在听的 %s《%s》", artist, title)
		}
		return fmt.Sprintf("%s 的演唱技巧、情感表达和歌词大意暂未分析完成，最后会核实它是否来源于动漫或电视剧。", trackLead)
	}
	return "等当前歌曲同步后，我会分析演唱技巧与情感、歌词大意，并核实它是否来源于动漫或电视剧。"
}

func buildContinuationSection(snapshot contextSnapshot) recommendationSection {
	listening := snapshot.ListeningSnapshot
	tone := "从你刚刚的耳朵状态继续，但把空间感和呼吸感再放大一点。"
	if listening.IsPlaying && listening.CurrentTrack != nil && listening.CurrentTrack.Artist != "" {
		tone = fmt.Sprintf("沿着 %s 的质感继续，但稍微给你更多留白。", listening.CurrentTrack.Artist)
	}

	songs := []recommendationSong{
		makeSong("cont-1", "Nightfall", "S N U G & Nuver", "Nightfall", sectionArt("nightfall"), "像是把你刚刚那种细腻情绪再往夜色里推进半步。", "library"),
		makeSong("cont-2", "Quiet Circuit", "Glass Array", "Low Voltage", sectionArt("quiet-circuit"), "节奏很稳，能把注意力留在手头事情上。", "outside"),
		makeSong("cont-3", "Rain Window", "Glass Array", "Quiet Circuit", sectionArt("rain-window"), "保留湿润空气感，但不至于太散。", "library"),
	}

	return recommendationSection{
		Title: "延续你现在的氛围",
		Tone:  tone,
		Songs: songs,
	}
}

func buildSceneSection(snapshot contextSnapshot) recommendationSection {
	scene := strings.Join(snapshot.SceneLabels, " · ")
	tone := "把现实场景作为第一原则，给你一组更贴合此刻节奏的歌。"
	if scene != "" {
		tone = "现在像是" + scene + "，这一组会更尊重你手头的事情。"
	}

	songs := []recommendationSong{
		makeSong("scene-1", "Ambient Compile", "Signal Harbor", "Night Buffer", sectionArt("ambient-compile"), "适合把注意力压回代码或文档本身。", "library"),
		makeSong("scene-2", "Soft Compile", "Static Bloom", "Night Buffer", sectionArt("soft-compile"), "颗粒感轻，适合长时间工作块。", "outside"),
		makeSong("scene-3", "Low Window Lights", "Neon Weeknight", "Late Shift", sectionArt("window-lights"), "给雨天和夜色一点暖色调的支点。", "outside"),
	}

	return recommendationSection{
		Title: "根据此刻场景给你切台",
		Tone:  tone,
		Songs: songs,
	}
}

func buildDiscoverySection(snapshot contextSnapshot) recommendationSection {
	tone := "最后这组故意偏离一点点，给你一点不会太冒险的新东西。"

	songs := []recommendationSong{
		makeSong("disc-1", "Paper Planes", "Hoogway", "Life Is For Living", sectionArt("paper-planes"), "旋律更显一点，但还是留着足够的呼吸空间。", "library"),
		makeSong("disc-2", "City After Rain", "Signal Harbor", "Cloud Memory", sectionArt("city-after-rain"), "给你一点陌生感，但氛围仍然安全。", "outside"),
		makeSong("disc-3", "Late Buffer", "Night Threads", "Thread Pool", sectionArt("late-buffer"), "把探索感放在音色层，不打断整体工作流。", "outside"),
	}

	return recommendationSection{
		Title: "给你一点偏离但不过分",
		Tone:  tone,
		Songs: songs,
	}
}

func makeSong(id, title, artist, album, artwork, reason, sourceType string) recommendationSong {
	return recommendationSong{
		ID:         id,
		Title:      title,
		Artist:     artist,
		Album:      album,
		Artwork:    artwork,
		Reason:     reason,
		SourceType: sourceType,
	}
}

func editorialNote(snapshot contextSnapshot) string {
	listening := snapshot.ListeningSnapshot
	if listening.CurrentTrack != nil {
		artist := defaultString(listening.CurrentTrack.Artist, "这位歌手")
		title := defaultString(listening.CurrentTrack.Title, "当前这首歌")
		return fmt.Sprintf("这一刊先围绕 %s《%s》的声音和作品气质展开。", artist, title)
	}
	return "这一刊会在歌曲同步后，优先围绕歌手和作品本身展开。"
}

func sectionArt(seed string) string {
	switch seed {
	case "nightfall":
		return "https://images.unsplash.com/photo-1500530855697-b586d89ba3ee?auto=format&fit=crop&w=1200&q=80"
	case "quiet-circuit":
		return "https://images.unsplash.com/photo-1516280440614-37939bbacd81?auto=format&fit=crop&w=1200&q=80"
	case "rain-window":
		return "https://images.unsplash.com/photo-1483412033650-1015ddeb83d1?auto=format&fit=crop&w=1200&q=80"
	case "ambient-compile":
		return "https://images.unsplash.com/photo-1511379938547-c1f69419868d?auto=format&fit=crop&w=1200&q=80"
	case "soft-compile":
		return "https://images.unsplash.com/photo-1494232410401-ad00d5433cfa?auto=format&fit=crop&w=1200&q=80"
	case "window-lights":
		return "https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?auto=format&fit=crop&w=1200&q=80"
	case "paper-planes":
		return "https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?auto=format&fit=crop&w=1200&q=80"
	case "city-after-rain":
		return "https://images.unsplash.com/photo-1514525253161-7a46d19cd819?auto=format&fit=crop&w=1200&q=80"
	case "late-buffer":
		return "https://images.unsplash.com/photo-1516280030429-27679b3dc9cf?auto=format&fit=crop&w=1200&q=80"
	default:
		return "https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?auto=format&fit=crop&w=1200&q=80"
	}
}

func contains(items []string, target string) bool {
	for _, item := range items {
		if item == target {
			return true
		}
	}
	return false
}

func defaultString(value, fallback string) string {
	if strings.TrimSpace(value) == "" {
		return fallback
	}
	return value
}

func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := strings.TrimSpace(r.Header.Get("Origin"))
		if origin != "" {
			if !isAllowedLocalOrigin(origin) {
				http.Error(w, "forbidden origin", http.StatusForbidden)
				return
			}
			w.Header().Set("Access-Control-Allow-Origin", origin)
			w.Header().Set("Vary", "Origin")
			w.Header().Set("Access-Control-Allow-Headers", "Content-Type")
			w.Header().Set("Access-Control-Allow-Methods", "GET,POST,OPTIONS")
		}
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func isAllowedLocalOrigin(origin string) bool {
	parsed, err := url.Parse(origin)
	if err != nil {
		return false
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return false
	}
	host := strings.ToLower(parsed.Hostname())
	return host == "127.0.0.1" || host == "localhost" || host == "::1"
}

func writeJSON(w http.ResponseWriter, payload any) {
	w.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(w).Encode(payload); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
	}
}
