package agent

import (
	"bufio"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const snapshotVersion = 2

type Config struct {
	RootDir        string
	Controller     MusicController
	LyricsProvider LyricsProvider
}

type DesktopAppSummary struct {
	AppName       string  `json:"appName"`
	BundleID      string  `json:"bundleId,omitempty"`
	DwellSeconds  int     `json:"dwellSeconds"`
	Frontmost     bool    `json:"frontmost,omitempty"`
	CPUPercent    float64 `json:"cpuPercent,omitempty"`
	MemoryBytes   int64   `json:"memoryBytes,omitempty"`
	ActivityScore float64 `json:"activityScore,omitempty"`
}

type DesktopSampler interface {
	Summary() []DesktopAppSummary
}

type Server struct {
	config         Config
	sampler        DesktopSampler
	controller     MusicController
	lyricsService  *LyricsService
	mux            *http.ServeMux
	mu             sync.Mutex
	lastResolution *playerPlayResponse
}

type snapshotMeta struct {
	Ready            bool   `json:"ready"`
	Version          int    `json:"version"`
	GeneratedAt      string `json:"generatedAt"`
	LastImportedAt   string `json:"lastImportedAt"`
	LibrarySongCount int    `json:"librarySongCount"`
	PlaylistCount    int    `json:"playlistCount"`
}

type libraryTrackSnapshot struct {
	TrackID      int      `json:"trackId"`
	Title        string   `json:"title"`
	Artist       string   `json:"artist"`
	Album        string   `json:"album"`
	Genre        string   `json:"genre"`
	DurationMS   int      `json:"durationMs"`
	PersistentID string   `json:"persistentId,omitempty"`
	AppleMusic   bool     `json:"appleMusic"`
	Kind         string   `json:"kind,omitempty"`
	Tags         []string `json:"tags"`
}

type libraryPlaylistSnapshot struct {
	Name     string `json:"name"`
	TrackIDs []int  `json:"trackIds"`
}

type tasteProfile struct {
	TopArtists []string `json:"topArtists"`
	TopGenres  []string `json:"topGenres"`
	MoodHint   string   `json:"moodHint"`
}

type libraryImport struct {
	Tracks    []libraryTrackSnapshot
	Playlists []libraryPlaylistSnapshot
}

func NewServer(config Config, sampler DesktopSampler) *Server {
	if config.RootDir == "" {
		config.RootDir = "."
	}
	if sampler == nil {
		sampler = noopSampler{}
	}
	controller := config.Controller
	if controller == nil {
		controller = newOSAScriptMusicController()
	}
	lyricsProvider := config.LyricsProvider
	if lyricsProvider == nil {
		lyricsProvider = NewLyricsProvider(nil)
	}

	s := &Server{
		config:        config,
		sampler:       sampler,
		controller:    controller,
		lyricsService: NewLyricsService(config.RootDir, lyricsProvider),
		mux:           http.NewServeMux(),
	}
	s.routes()
	return s
}

func (s *Server) Handler() http.Handler {
	return withCORS(s.mux)
}

func (s *Server) routes() {
	s.mux.HandleFunc("/v1/local/health", s.handleHealth)
	s.mux.HandleFunc("/v1/local/desktop-summary", s.handleDesktopSummary)
	s.mux.HandleFunc("/v1/local/snapshot-status", s.handleSnapshotStatus)
	s.mux.HandleFunc("/v1/local/import-library", s.handleImportLibrary)
	s.mux.HandleFunc("/v1/local/library-tracks", s.handleLibraryTracks)
	s.mux.HandleFunc("/v1/local/lyrics", s.handleLyrics)
	s.mux.HandleFunc("/v1/local/lyrics/cache", s.handleLyricsCache)
	s.mux.HandleFunc("/v1/local/lyrics/search", s.handleLyricsSearch)
	s.mux.HandleFunc("/v1/local/player/state", s.handlePlayerState)
	s.mux.HandleFunc("/v1/local/player/play", s.handlePlayerPlay)
	s.mux.HandleFunc("/v1/local/player/pause", s.handlePlayerPause)
	s.mux.HandleFunc("/v1/local/player/resume", s.handlePlayerResume)
	s.mux.HandleFunc("/v1/local/player/previous", s.handlePlayerPrevious)
	s.mux.HandleFunc("/v1/local/player/restart", s.handlePlayerRestart)
	s.mux.HandleFunc("/v1/local/player/playpause", s.handlePlayerPlayPause)
	s.mux.HandleFunc("/v1/local/player/next", s.handlePlayerNext)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, map[string]any{"status": "ok"})
}

func (s *Server) handleDesktopSummary(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, map[string]any{"items": s.sampler.Summary()})
}

func (s *Server) handleSnapshotStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	meta, err := s.readSnapshotMeta()
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeJSON(w, snapshotMeta{})
			return
		}
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	if meta.Version < snapshotVersion {
		meta.Ready = false
	}
	writeJSON(w, meta)
}

func (s *Server) handleImportLibrary(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	imported, err := s.importLibrary()
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	meta, err := s.readSnapshotMeta()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	writeJSON(w, map[string]any{
		"status":           "imported",
		"trackCount":       len(imported.Tracks),
		"playlistCount":    len(imported.Playlists),
		"lastImportedAt":   meta.LastImportedAt,
		"librarySongCount": meta.LibrarySongCount,
	})
}

func (s *Server) handleLibraryTracks(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	limit := 8
	if raw := r.URL.Query().Get("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}

	tracks, err := s.readSnapshotTracks(limit)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeJSON(w, map[string]any{"items": []libraryTrackSnapshot{}})
			return
		}
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	writeJSON(w, map[string]any{"items": tracks})
}

func (s *Server) handleLyrics(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	req := lyricsSearchRequest{
		Query:           r.URL.Query().Get("query"),
		Title:           r.URL.Query().Get("title"),
		Artist:          r.URL.Query().Get("artist"),
		Album:           r.URL.Query().Get("album"),
		DurationSeconds: floatFromQuery(r.URL.Query().Get("duration")),
	}
	resp, err := s.lyricsService.Load(req)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	writeJSON(w, resp)
}

func (s *Server) handleLyricsCache(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var payload lyricsCacheSelectionRequest
	if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	req := lyricsSearchRequest{
		Title:           payload.Title,
		Artist:          payload.Artist,
		Album:           payload.Album,
		DurationSeconds: payload.DurationSeconds,
	}
	resp, err := s.lyricsService.SaveSelection(req, payload.Candidate)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	writeJSON(w, resp)
}

func (s *Server) handleLyricsSearch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	req := lyricsSearchRequest{
		Query:           r.URL.Query().Get("query"),
		Title:           r.URL.Query().Get("title"),
		Artist:          r.URL.Query().Get("artist"),
		Album:           r.URL.Query().Get("album"),
		DurationSeconds: floatFromQuery(r.URL.Query().Get("duration")),
	}
	limit := 8
	if raw := r.URL.Query().Get("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}

	resp, err := s.lyricsService.SearchCandidates(req, limit)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	writeJSON(w, resp)
}

func (s *Server) handlePlayerState(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	includeArtwork := r.URL.Query().Get("artwork") != "0"
	var (
		state playerStateResponse
		err   error
	)
	if optController, ok := s.controller.(artworkOptionalStateProvider); ok {
		state, err = optController.StateWithOptions(includeArtwork)
	} else {
		state, err = s.controller.State()
		if err == nil && !includeArtwork && state.CurrentTrack != nil {
			state.CurrentTrack.ArtworkDataURL = ""
		}
	}
	if err != nil {
		capabilities := s.controller.Capabilities()
		state = playerStateResponse{
			AppRunning:             processRunning("Music"),
			PlayerState:            "unknown",
			AutomationAvailable:    capabilities.AutomationAvailable,
			AccessibilityAvailable: capabilities.AccessibilityAvailable,
		}
	}
	state.LastResolution = s.getLastResolution()
	if state.LastResolution == nil {
		if provider, ok := s.controller.(lastResolutionProvider); ok {
			state.LastResolution = provider.LastResolution()
		}
	}
	writeJSON(w, state)
}

func (s *Server) handlePlayerPlay(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req playerPlayRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	resp := s.playTrack(req)
	writeJSON(w, resp)
}

func (s *Server) handlePlayerPause(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	resp := playerPlayResponse{Status: "ok", Message: "已暂停本地 Music 播放"}
	if err := s.controller.Pause(); err != nil {
		resp.Status = "error"
		resp.Message = err.Error()
	}
	s.setLastResolution(resp)
	writeJSON(w, resp)
}

func (s *Server) handlePlayerResume(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	resp := playerPlayResponse{Status: "ok", Message: "已继续本地 Music 播放"}
	if err := s.controller.Resume(); err != nil {
		resp.Status = "error"
		resp.Message = err.Error()
	}
	s.setLastResolution(resp)
	writeJSON(w, resp)
}

func (s *Server) handlePlayerPrevious(w http.ResponseWriter, r *http.Request) {
	s.handleTransportControl(w, r, "previous_track", "已切到上一首本地 Music 歌曲", s.controller.Previous)
}

func (s *Server) handlePlayerRestart(w http.ResponseWriter, r *http.Request) {
	s.handleTransportControl(w, r, "restart_track", "已回到当前本地 Music 歌曲开头", s.controller.Restart)
}

func (s *Server) handlePlayerPlayPause(w http.ResponseWriter, r *http.Request) {
	s.handleTransportControl(w, r, "playpause", "已切换本地 Music 播放状态", s.controller.PlayPause)
}

func (s *Server) handlePlayerNext(w http.ResponseWriter, r *http.Request) {
	s.handleTransportControl(w, r, "next_track", "已切到下一首本地 Music 歌曲", s.controller.Next)
}

func (s *Server) handleTransportControl(w http.ResponseWriter, r *http.Request, resolution, message string, control func() error) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	resp := playerPlayResponse{
		Status:     "ok",
		Resolution: resolution,
		Message:    message,
	}
	if err := control(); err != nil {
		resp.Status = "error"
		resp.Message = err.Error()
	}
	s.setLastResolution(resp)
	writeJSON(w, resp)
}

func (s *Server) importLibrary() (libraryImport, error) {
	source := filepath.Join(s.config.RootDir, "input", "music-library.xml")
	file, err := os.Open(source)
	if err != nil {
		return libraryImport{}, err
	}
	defer file.Close()

	imported, err := parseLibraryXML(file)
	if err != nil {
		return libraryImport{}, err
	}
	if err := s.writeSnapshots(imported); err != nil {
		return libraryImport{}, err
	}
	return imported, nil
}

func (s *Server) writeSnapshots(imported libraryImport) error {
	snapshotDir := filepath.Join(s.config.RootDir, "snapshot")
	if err := os.MkdirAll(snapshotDir, 0o755); err != nil {
		return err
	}

	tracksPath := filepath.Join(snapshotDir, "tracks.jsonl")
	tracksFile, err := os.Create(tracksPath)
	if err != nil {
		return err
	}
	defer tracksFile.Close()

	writer := bufio.NewWriter(tracksFile)
	for _, track := range imported.Tracks {
		line, err := json.Marshal(track)
		if err != nil {
			return err
		}
		if _, err := writer.Write(append(line, '\n')); err != nil {
			return err
		}
	}
	if err := writer.Flush(); err != nil {
		return err
	}

	if err := writeJSONFile(filepath.Join(snapshotDir, "playlists.json"), imported.Playlists); err != nil {
		return err
	}

	stats := map[string]any{
		"songCount":     len(imported.Tracks),
		"playlistCount": len(imported.Playlists),
	}
	if err := writeJSONFile(filepath.Join(snapshotDir, "library_stats.json"), stats); err != nil {
		return err
	}

	profile := buildTasteProfile(imported.Tracks)
	if err := writeJSONFile(filepath.Join(snapshotDir, "taste_profile.json"), profile); err != nil {
		return err
	}

	now := time.Now().Format(time.RFC3339)
	meta := snapshotMeta{
		Ready:            true,
		Version:          snapshotVersion,
		GeneratedAt:      now,
		LastImportedAt:   now,
		LibrarySongCount: len(imported.Tracks),
		PlaylistCount:    len(imported.Playlists),
	}
	return writeJSONFile(filepath.Join(snapshotDir, "meta.json"), meta)
}

func (s *Server) readSnapshotMeta() (snapshotMeta, error) {
	var meta snapshotMeta
	path := filepath.Join(s.config.RootDir, "snapshot", "meta.json")
	bytes, err := os.ReadFile(path)
	if err != nil {
		return meta, err
	}
	if err := json.Unmarshal(bytes, &meta); err != nil {
		return meta, err
	}
	return meta, nil
}

func (s *Server) readSnapshotTracks(limit int) ([]libraryTrackSnapshot, error) {
	path := filepath.Join(s.config.RootDir, "snapshot", "tracks.jsonl")
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()

	scanner := bufio.NewScanner(file)
	tracks := make([]libraryTrackSnapshot, 0, limit)
	for scanner.Scan() {
		var track libraryTrackSnapshot
		if err := json.Unmarshal(scanner.Bytes(), &track); err != nil {
			return nil, err
		}
		tracks = append(tracks, track)
		if len(tracks) == limit {
			break
		}
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	return tracks, nil
}

func buildTasteProfile(tracks []libraryTrackSnapshot) tasteProfile {
	artistCount := map[string]int{}
	genreCount := map[string]int{}
	for _, track := range tracks {
		artistCount[track.Artist]++
		genreCount[track.Genre]++
	}
	return tasteProfile{
		TopArtists: topKeys(artistCount, 3),
		TopGenres:  topKeys(genreCount, 3),
		MoodHint:   "夜间专注",
	}
}

func topKeys(counts map[string]int, limit int) []string {
	type pair struct {
		Key   string
		Count int
	}
	pairs := make([]pair, 0, len(counts))
	for key, count := range counts {
		pairs = append(pairs, pair{Key: key, Count: count})
	}
	sort.Slice(pairs, func(i, j int) bool {
		if pairs[i].Count == pairs[j].Count {
			return pairs[i].Key < pairs[j].Key
		}
		return pairs[i].Count > pairs[j].Count
	})
	out := make([]string, 0, limit)
	for _, pair := range pairs {
		if pair.Key == "" {
			continue
		}
		out = append(out, pair.Key)
		if len(out) == limit {
			break
		}
	}
	return out
}

func parseLibraryXML(r io.Reader) (libraryImport, error) {
	rootValue, err := parsePlistDocument(r)
	if err != nil {
		return libraryImport{}, err
	}

	rootMap, ok := rootValue.(map[string]any)
	if !ok {
		return libraryImport{}, fmt.Errorf("library root is not a dict")
	}

	rawTracks, ok := rootMap["Tracks"].(map[string]any)
	if !ok {
		return libraryImport{}, fmt.Errorf("missing Tracks section")
	}

	imported := libraryImport{
		Tracks: make([]libraryTrackSnapshot, 0, len(rawTracks)),
	}
	for _, rawTrack := range rawTracks {
		trackMap, ok := rawTrack.(map[string]any)
		if !ok {
			continue
		}
		imported.Tracks = append(imported.Tracks, libraryTrackSnapshot{
			TrackID:      intFromAny(trackMap["Track ID"]),
			Title:        stringFromAny(trackMap["Name"]),
			Artist:       stringFromAny(trackMap["Artist"]),
			Album:        stringFromAny(trackMap["Album"]),
			Genre:        stringFromAny(trackMap["Genre"]),
			DurationMS:   intFromAny(trackMap["Total Time"]),
			PersistentID: stringFromAny(trackMap["Persistent ID"]),
			AppleMusic:   boolFromAny(trackMap["Apple Music"]),
			Kind:         stringFromAny(trackMap["Kind"]),
			Tags:         []string{"manual-import"},
		})
	}
	sort.Slice(imported.Tracks, func(i, j int) bool {
		return imported.Tracks[i].TrackID < imported.Tracks[j].TrackID
	})

	rawPlaylists, _ := rootMap["Playlists"].([]any)
	imported.Playlists = make([]libraryPlaylistSnapshot, 0, len(rawPlaylists))
	for _, rawPlaylist := range rawPlaylists {
		playlistMap, ok := rawPlaylist.(map[string]any)
		if !ok {
			continue
		}
		trackIDs := make([]int, 0)
		items, _ := playlistMap["Playlist Items"].([]any)
		for _, item := range items {
			itemMap, ok := item.(map[string]any)
			if !ok {
				continue
			}
			trackIDs = append(trackIDs, intFromAny(itemMap["Track ID"]))
		}
		imported.Playlists = append(imported.Playlists, libraryPlaylistSnapshot{
			Name:     stringFromAny(playlistMap["Name"]),
			TrackIDs: trackIDs,
		})
	}
	return imported, nil
}

func parsePlistDocument(r io.Reader) (any, error) {
	decoder := xml.NewDecoder(r)
	for {
		token, err := decoder.Token()
		if err != nil {
			return nil, err
		}
		start, ok := token.(xml.StartElement)
		if !ok {
			continue
		}
		if start.Name.Local != "plist" {
			continue
		}
		for {
			token, err := decoder.Token()
			if err != nil {
				return nil, err
			}
			start, ok := token.(xml.StartElement)
			if ok {
				return parsePlistValue(decoder, start)
			}
		}
	}
}

func parsePlistValue(decoder *xml.Decoder, start xml.StartElement) (any, error) {
	switch start.Name.Local {
	case "dict":
		result := map[string]any{}
		for {
			token, err := decoder.Token()
			if err != nil {
				return nil, err
			}
			switch item := token.(type) {
			case xml.EndElement:
				if item.Name.Local == "dict" {
					return result, nil
				}
			case xml.StartElement:
				if item.Name.Local != "key" {
					return nil, fmt.Errorf("expected key in dict, got %s", item.Name.Local)
				}
				var key string
				if err := decoder.DecodeElement(&key, &item); err != nil {
					return nil, err
				}
				token, err = nextStartToken(decoder)
				if err != nil {
					return nil, err
				}
				valueStart := token.(xml.StartElement)
				value, err := parsePlistValue(decoder, valueStart)
				if err != nil {
					return nil, err
				}
				result[key] = value
			}
		}
	case "array":
		result := make([]any, 0)
		for {
			token, err := decoder.Token()
			if err != nil {
				return nil, err
			}
			switch item := token.(type) {
			case xml.EndElement:
				if item.Name.Local == "array" {
					return result, nil
				}
			case xml.StartElement:
				value, err := parsePlistValue(decoder, item)
				if err != nil {
					return nil, err
				}
				result = append(result, value)
			}
		}
	case "string":
		var value string
		if err := decoder.DecodeElement(&value, &start); err != nil {
			return nil, err
		}
		return value, nil
	case "integer":
		var value string
		if err := decoder.DecodeElement(&value, &start); err != nil {
			return nil, err
		}
		n, err := strconv.Atoi(strings.TrimSpace(value))
		if err != nil {
			return nil, err
		}
		return n, nil
	case "true":
		if err := decoder.Skip(); err != nil {
			return nil, err
		}
		return true, nil
	case "false":
		if err := decoder.Skip(); err != nil {
			return nil, err
		}
		return false, nil
	default:
		var discard string
		if err := decoder.DecodeElement(&discard, &start); err != nil {
			return nil, err
		}
		return discard, nil
	}
}

func nextStartToken(decoder *xml.Decoder) (xml.Token, error) {
	for {
		token, err := decoder.Token()
		if err != nil {
			return nil, err
		}
		if _, ok := token.(xml.StartElement); ok {
			return token, nil
		}
	}
}

func stringFromAny(value any) string {
	switch typed := value.(type) {
	case string:
		return typed
	default:
		return ""
	}
}

func intFromAny(value any) int {
	switch typed := value.(type) {
	case int:
		return typed
	case int64:
		return int(typed)
	case float64:
		return int(typed)
	default:
		return 0
	}
}

func floatFromQuery(value string) float64 {
	if strings.TrimSpace(value) == "" {
		return 0
	}
	parsed, err := strconv.ParseFloat(value, 64)
	if err != nil {
		return 0
	}
	return parsed
}

func boolFromAny(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	default:
		return false
	}
}

func writeJSONFile(path string, payload any) error {
	bytes, err := json.MarshalIndent(payload, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, bytes, 0o644)
}

type noopSampler struct{}

func (noopSampler) Summary() []DesktopAppSummary {
	return nil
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

func (s *Server) playTrack(req playerPlayRequest) playerPlayResponse {
	if resolved, ok, resp := s.tryPlayByPersistentID(req); ok {
		resp.ResolvedTrack = mergeResolvedTrack(req, resolved)
		s.setLastResolution(resp)
		return resp
	}

	if resolved, ok, resp := s.tryPlayByLocalMatch(req); ok {
		resp.ResolvedTrack = mergeResolvedTrack(req, resolved)
		s.setLastResolution(resp)
		return resp
	}

	if req.AllowSearchFallback {
		searchQuery := buildPlaybackSearchQuery(req.Title, req.Artist, req.Album)
		result, err := s.controller.SearchAndPlay(searchQuery)
		resp := playerPlayResponse{
			Status:        "ok",
			Resolution:    "search_results_opened",
			ResolvedTrack: result.ResolvedTrack,
			SearchQuery:   searchQuery,
			Message:       "已切到 Music 搜索结果页，请确认目标歌曲。",
		}
		if err == nil {
			if result.Resolution != "" {
				resp.Resolution = result.Resolution
			}
			if result.Message != "" {
				resp.Message = result.Message
			}
		} else {
			resp.Status = "error"
			resp.Message = err.Error()
		}
		s.setLastResolution(resp)
		return resp
	}

	resp := playerPlayResponse{
		Status:     "error",
		Resolution: "no_local_match",
		Message:    "当前歌曲既不在本地曲库中，也没有启用搜索兜底。",
	}
	s.setLastResolution(resp)
	return resp
}

func (s *Server) tryPlayByPersistentID(req playerPlayRequest) (*resolvedTrack, bool, playerPlayResponse) {
	if strings.TrimSpace(req.PersistentID) == "" {
		return nil, false, playerPlayResponse{}
	}

	resolved, err := s.controller.PlayPersistentID(req.PersistentID)
	if err != nil {
		return nil, false, playerPlayResponse{}
	}

	return resolved, true, playerPlayResponse{
		Status:     "ok",
		Resolution: "exact_persistent_id",
		Message:    "已开始播放曲库中的目标歌曲。",
	}
}

func (s *Server) tryPlayByLocalMatch(req playerPlayRequest) (*resolvedTrack, bool, playerPlayResponse) {
	tracks, err := s.readSnapshotTracks(0)
	if err != nil || len(tracks) == 0 {
		return nil, false, playerPlayResponse{}
	}

	match := findBestLocalMatch(req, tracks)
	if match == nil || strings.TrimSpace(match.PersistentID) == "" {
		return nil, false, playerPlayResponse{}
	}

	resolved, err := s.controller.PlayPersistentID(match.PersistentID)
	if err != nil {
		return nil, false, playerPlayResponse{}
	}

	return resolved, true, playerPlayResponse{
		Status:     "ok",
		Resolution: "local_fuzzy_match",
		Message:    "已通过本地曲库匹配到目标歌曲并开始播放。",
	}
}

func findBestLocalMatch(req playerPlayRequest, tracks []libraryTrackSnapshot) *libraryTrackSnapshot {
	title := normalizePlaybackText(req.Title)
	artist := normalizePlaybackText(req.Artist)
	album := normalizePlaybackText(req.Album)

	if title == "" {
		return nil
	}

	candidates := make([]libraryTrackSnapshot, 0, 4)
	for _, track := range tracks {
		if normalizePlaybackText(track.Title) != title {
			continue
		}
		if artist != "" && normalizePlaybackText(track.Artist) != artist {
			continue
		}
		candidates = append(candidates, track)
	}
	if len(candidates) == 1 {
		return &candidates[0]
	}
	if len(candidates) > 1 && album != "" {
		albumMatches := make([]libraryTrackSnapshot, 0, len(candidates))
		for _, track := range candidates {
			if normalizePlaybackText(track.Album) == album {
				albumMatches = append(albumMatches, track)
			}
		}
		if len(albumMatches) == 1 {
			return &albumMatches[0]
		}
	}
	return nil
}

func normalizePlaybackText(value string) string {
	return strings.Join(strings.Fields(strings.ToLower(value)), " ")
}

func buildPlaybackSearchQuery(parts ...string) string {
	filtered := make([]string, 0, len(parts))
	for _, part := range parts {
		trimmed := strings.TrimSpace(part)
		if trimmed != "" {
			filtered = append(filtered, trimmed)
		}
	}
	return strings.Join(filtered, " ")
}

func mergeResolvedTrack(req playerPlayRequest, resolved *resolvedTrack) *resolvedTrack {
	if resolved == nil {
		resolved = &resolvedTrack{}
	}
	if resolved.Title == "" {
		resolved.Title = req.Title
	}
	if resolved.Artist == "" {
		resolved.Artist = req.Artist
	}
	if resolved.Album == "" {
		resolved.Album = req.Album
	}
	if resolved.PersistentID == "" {
		resolved.PersistentID = req.PersistentID
	}
	return resolved
}

func (s *Server) setLastResolution(resp playerPlayResponse) {
	s.mu.Lock()
	defer s.mu.Unlock()
	copy := resp
	s.lastResolution = &copy
}

func (s *Server) getLastResolution() *playerPlayResponse {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.lastResolution == nil {
		return nil
	}
	copy := *s.lastResolution
	return &copy
}
