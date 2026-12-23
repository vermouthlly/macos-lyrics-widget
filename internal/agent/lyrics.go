package agent

import (
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

type LyricsProvider interface {
	Search(req lyricsSearchRequest) (fetchedLyrics, error)
}

type LyricsCandidateProvider interface {
	SearchCandidates(req lyricsSearchRequest, limit int) ([]fetchedLyrics, error)
}

type LyricsService struct {
	rootDir  string
	provider LyricsProvider
}

type lyricsSearchRequest struct {
	Query           string
	Title           string
	Artist          string
	Album           string
	DurationSeconds float64
}

type fetchedLyrics struct {
	Provider     string  `json:"provider,omitempty"`
	ID           string  `json:"id,omitempty"`
	TrackName    string  `json:"trackName"`
	ArtistName   string  `json:"artistName"`
	AlbumName    string  `json:"albumName"`
	Duration     float64 `json:"duration,omitempty"`
	SyncedLyrics string  `json:"syncedLyrics"`
	PlainLyrics  string  `json:"plainLyrics"`
}

type lyricsResponse struct {
	Status     string       `json:"status"`
	Source     string       `json:"source"`
	Provider   string       `json:"provider,omitempty"`
	CacheKey   string       `json:"cacheKey"`
	SearchMode string       `json:"searchMode,omitempty"`
	Track      lyricsTrack  `json:"track"`
	Lines      []lyricsLine `json:"lines"`
	Message    string       `json:"message,omitempty"`
	CachedAt   string       `json:"cachedAt,omitempty"`
}

type lyricsSearchResponse struct {
	Status     string            `json:"status"`
	Provider   string            `json:"provider,omitempty"`
	Candidates []lyricsCandidate `json:"candidates"`
	Message    string            `json:"message,omitempty"`
}

type lyricsCandidate struct {
	ID              string       `json:"id"`
	Provider        string       `json:"provider,omitempty"`
	Source          string       `json:"source,omitempty"`
	SearchMode      string       `json:"searchMode,omitempty"`
	Track           lyricsTrack  `json:"track"`
	DurationSeconds float64      `json:"durationSeconds,omitempty"`
	Lines           []lyricsLine `json:"lines"`
}

type lyricsCacheSelectionRequest struct {
	Title           string          `json:"title"`
	Artist          string          `json:"artist"`
	Album           string          `json:"album,omitempty"`
	DurationSeconds float64         `json:"durationSeconds,omitempty"`
	Candidate       lyricsCandidate `json:"candidate"`
}

type lyricsTrack struct {
	Title  string `json:"title"`
	Artist string `json:"artist"`
	Album  string `json:"album,omitempty"`
}

type lyricsLine struct {
	TimeMS int    `json:"timeMs"`
	Text   string `json:"text"`
}

type lrclibProvider struct {
	client  *http.Client
	baseURL string
}

type neteaseLyricsProvider struct {
	client  *http.Client
	baseURL string
}

type fallbackLyricsProvider struct {
	providers []LyricsProvider
}

type lrclibSearchResult struct {
	ID           int     `json:"id"`
	TrackName    string  `json:"trackName"`
	ArtistName   string  `json:"artistName"`
	AlbumName    string  `json:"albumName"`
	Duration     float64 `json:"duration"`
	Instrumental bool    `json:"instrumental"`
	PlainLyrics  string  `json:"plainLyrics"`
	SyncedLyrics string  `json:"syncedLyrics"`
}

type neteaseSearchResponse struct {
	Result struct {
		Songs []struct {
			ID      int64  `json:"id"`
			Name    string `json:"name"`
			Artists []struct {
				Name string `json:"name"`
			} `json:"artists"`
			Album struct {
				Name string `json:"name"`
			} `json:"album"`
			Duration float64 `json:"duration"`
		} `json:"songs"`
	} `json:"result"`
}

type neteaseLyricResponse struct {
	NoLyric     bool `json:"nolyric"`
	Uncollected bool `json:"uncollected"`
	Lyric       struct {
		Value string `json:"lyric"`
	} `json:"lrc"`
}

var lrcTimestampPattern = regexp.MustCompile(`\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]`)
var lyricsVersionSuffixPattern = regexp.MustCompile(`(?i)\s*[\(（\[【][^\)）\]】]*(?:live|remaster(?:ed)?|feat\.?|ft\.?|version|edit|mix|mono|stereo|原唱|现场|重制|版本)[^\)）\]】]*[\)）\]】]\s*$`)
var lyricsDashSuffixPattern = regexp.MustCompile(`(?i)\s+[-–—]\s*(?:live|remaster(?:ed)?|version|edit|mix|mono|stereo|现场|重制|版本).*$`)

func NewLyricsService(rootDir string, provider LyricsProvider) *LyricsService {
	if rootDir == "" {
		rootDir = "."
	}
	return &LyricsService{
		rootDir:  rootDir,
		provider: provider,
	}
}

func NewLRCLibProvider(client *http.Client) LyricsProvider {
	if client == nil {
		client = &http.Client{Timeout: 5 * time.Second}
	}
	return &lrclibProvider{client: client, baseURL: "https://lrclib.net/api"}
}

func NewLyricsProvider(client *http.Client) LyricsProvider {
	if client == nil {
		client = &http.Client{Timeout: 5 * time.Second}
	}
	return &fallbackLyricsProvider{
		providers: []LyricsProvider{
			&lrclibProvider{client: client, baseURL: "https://lrclib.net/api"},
			&neteaseLyricsProvider{client: client, baseURL: "https://music.163.com/api"},
		},
	}
}

func (s *LyricsService) Load(req lyricsSearchRequest) (lyricsResponse, error) {
	req = normalizeLyricsRequest(req)
	if req.Query == "" && (req.Title == "" || req.Artist == "") {
		return lyricsResponse{}, errors.New("missing title or artist")
	}

	cacheKey := lyricsCacheKey(req)
	if cached, ok := s.readCache(cacheKey); ok {
		cached.Source = "cache"
		return cached, nil
	}

	fetched, err := s.provider.Search(req)
	if err != nil {
		return lyricsErrorResponse(req, cacheKey, "歌词搜索暂时不可用"), nil
	}

	lines, searchMode := lyricsLinesForResult(fetched)
	if len(lines) == 0 {
		resp := noLyricsResponse(req, cacheKey, "当前没有可以同步的歌词。")
		_ = s.writeCache(resp)
		return resp, nil
	}

	resp := lyricsResponse{
		Status:     "ok",
		Source:     "remote",
		Provider:   defaultLyricsString(fetched.Provider, "unknown"),
		CacheKey:   cacheKey,
		SearchMode: searchMode,
		Track: lyricsTrack{
			Title:  defaultLyricsString(fetched.TrackName, req.Title),
			Artist: defaultLyricsString(fetched.ArtistName, req.Artist),
			Album:  defaultLyricsString(fetched.AlbumName, req.Album),
		},
		Lines:    lines,
		CachedAt: time.Now().Format(time.RFC3339),
	}
	_ = s.writeCache(resp)
	return resp, nil
}

func (s *LyricsService) SearchCandidates(req lyricsSearchRequest, limit int) (lyricsSearchResponse, error) {
	req = normalizeLyricsRequest(req)
	if lyricsFuzzyQuery(req) == "" {
		return lyricsSearchResponse{}, errors.New("missing title or artist")
	}
	if limit <= 0 || limit > 12 {
		limit = 8
	}

	provider, ok := s.provider.(LyricsCandidateProvider)
	if !ok {
		fetched, err := s.provider.Search(req)
		if err != nil {
			return lyricsSearchResponse{
				Status:     "error",
				Provider:   "multi",
				Candidates: []lyricsCandidate{},
				Message:    "歌词搜索暂时不可用",
			}, nil
		}
		return buildLyricsCandidatesResponse([]fetchedLyrics{fetched}, limit), nil
	}

	results, err := provider.SearchCandidates(req, limit)
	if err != nil {
		return lyricsSearchResponse{
			Status:     "error",
			Provider:   "multi",
			Candidates: []lyricsCandidate{},
			Message:    "歌词搜索暂时不可用",
		}, nil
	}
	return buildLyricsCandidatesResponse(results, limit), nil
}

func (s *LyricsService) SaveSelection(req lyricsSearchRequest, candidate lyricsCandidate) (lyricsResponse, error) {
	req = normalizeLyricsRequest(req)
	if req.Title == "" || req.Artist == "" {
		return lyricsResponse{}, errors.New("missing title or artist")
	}
	if len(candidate.Lines) == 0 {
		return lyricsResponse{}, errors.New("missing lyrics lines")
	}

	cacheKey := lyricsCacheKey(req)
	resp := lyricsResponse{
		Status:     "ok",
		Source:     "manual",
		Provider:   defaultLyricsString(candidate.Provider, candidate.Source),
		CacheKey:   cacheKey,
		SearchMode: defaultLyricsString(candidate.SearchMode, "manual"),
		Track: lyricsTrack{
			Title:  defaultLyricsString(candidate.Track.Title, req.Title),
			Artist: defaultLyricsString(candidate.Track.Artist, req.Artist),
			Album:  defaultLyricsString(candidate.Track.Album, req.Album),
		},
		Lines:    candidate.Lines,
		CachedAt: time.Now().Format(time.RFC3339),
	}
	if err := s.writeCache(resp); err != nil {
		return lyricsResponse{}, err
	}
	return resp, nil
}

func (p *lrclibProvider) Search(req lyricsSearchRequest) (fetchedLyrics, error) {
	if req.Query == "" && req.Title != "" && req.Artist != "" && req.DurationSeconds > 0 {
		result, found, err := p.getExact(req)
		if err == nil && found {
			return result, nil
		}
	}
	results, err := p.SearchCandidates(req, 1)
	if err != nil {
		return fetchedLyrics{}, err
	}
	if len(results) == 0 {
		return fetchedLyrics{}, nil
	}
	return results[0], nil
}

func (p *lrclibProvider) SearchCandidates(req lyricsSearchRequest, limit int) ([]fetchedLyrics, error) {
	queries := lyricsSearchQueries(req)
	if len(queries) == 0 {
		return nil, errors.New("missing title or artist")
	}
	results := make([]fetchedLyrics, 0)
	seen := make(map[string]bool)
	var lastErr error
	for _, value := range queries {
		fetched, err := p.searchQuery(value)
		if err != nil {
			lastErr = err
			continue
		}
		for _, result := range fetched {
			key := lyricsResultKey(result)
			if !seen[key] {
				seen[key] = true
				results = append(results, result)
			}
		}
	}
	if len(results) == 0 && lastErr != nil {
		return nil, lastErr
	}
	rankFetchedLyrics(results, req)
	return limitFetchedLyrics(results, limit), nil
}

func (p *lrclibProvider) getExact(req lyricsSearchRequest) (fetchedLyrics, bool, error) {
	query := url.Values{}
	query.Set("track_name", req.Title)
	query.Set("artist_name", req.Artist)
	query.Set("album_name", req.Album)
	query.Set("duration", strconv.Itoa(int(req.DurationSeconds+0.5)))

	var result lrclibSearchResult
	status, err := getLyricsJSON(p.client, p.baseURL+"/get?"+query.Encode(), &result)
	if status == http.StatusNotFound {
		return fetchedLyrics{}, false, nil
	}
	if err != nil {
		return fetchedLyrics{}, false, err
	}
	if result.Instrumental {
		return fetchedLyrics{}, false, nil
	}
	fetched := fetchedLyricsFromLRCLibResult(result)
	if lines, _ := lyricsLinesForResult(fetched); len(lines) == 0 {
		return fetchedLyrics{}, false, nil
	}
	return fetched, true, nil
}

func (p *lrclibProvider) searchQuery(value string) ([]fetchedLyrics, error) {
	query := url.Values{}
	query.Set("q", value)
	var apiResults []lrclibSearchResult
	_, err := getLyricsJSON(p.client, p.baseURL+"/search?"+query.Encode(), &apiResults)
	if err != nil {
		return nil, err
	}
	results := make([]fetchedLyrics, 0, len(apiResults))
	for _, result := range apiResults {
		if result.Instrumental {
			continue
		}
		fetched := fetchedLyricsFromLRCLibResult(result)
		if lines, _ := lyricsLinesForResult(fetched); len(lines) > 0 {
			results = append(results, fetched)
		}
	}
	return results, nil
}

func (p *neteaseLyricsProvider) Search(req lyricsSearchRequest) (fetchedLyrics, error) {
	results, err := p.SearchCandidates(req, 1)
	if err != nil || len(results) == 0 {
		return fetchedLyrics{}, err
	}
	return results[0], nil
}

func (p *neteaseLyricsProvider) SearchCandidates(req lyricsSearchRequest, limit int) ([]fetchedLyrics, error) {
	query := lyricsFuzzyQuery(normalizedLyricsSearchRequest(req))
	if query == "" {
		return nil, errors.New("missing title or artist")
	}
	form := url.Values{}
	form.Set("s", query)
	form.Set("type", "1")
	form.Set("limit", strconv.Itoa(maxLyricsSearchLimit(limit)))
	form.Set("offset", "0")

	httpReq, err := http.NewRequest(http.MethodPost, p.baseURL+"/search/get/web", strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	httpReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	setLyricsRequestHeaders(httpReq)

	var searchResp neteaseSearchResponse
	if err := doLyricsJSON(p.client, httpReq, &searchResp); err != nil {
		return nil, err
	}
	candidates := make([]fetchedLyrics, 0, len(searchResp.Result.Songs))
	for _, song := range searchResp.Result.Songs {
		artistNames := make([]string, 0, len(song.Artists))
		for _, artist := range song.Artists {
			if strings.TrimSpace(artist.Name) != "" {
				artistNames = append(artistNames, artist.Name)
			}
		}
		candidates = append(candidates, fetchedLyrics{
			Provider:   "netease",
			ID:         strconv.FormatInt(song.ID, 10),
			TrackName:  song.Name,
			ArtistName: strings.Join(artistNames, " / "),
			AlbumName:  song.Album.Name,
			Duration:   song.Duration / 1000,
		})
	}
	rankFetchedLyrics(candidates, req)
	results := make([]fetchedLyrics, 0, limit)
	for _, fetched := range candidates {
		songID, err := strconv.ParseInt(fetched.ID, 10, 64)
		if err != nil {
			continue
		}
		if err := p.loadLyrics(songID, &fetched); err != nil {
			continue
		}
		if lines, _ := lyricsLinesForResult(fetched); len(lines) > 0 {
			results = append(results, fetched)
			if limit > 0 && len(results) >= limit {
				break
			}
		}
	}
	return limitFetchedLyrics(results, limit), nil
}

func (p *neteaseLyricsProvider) loadLyrics(songID int64, result *fetchedLyrics) error {
	query := url.Values{}
	query.Set("id", strconv.FormatInt(songID, 10))
	query.Set("lv", "-1")
	query.Set("kv", "-1")
	query.Set("tv", "-1")
	var lyricResp neteaseLyricResponse
	_, err := getLyricsJSON(p.client, p.baseURL+"/song/lyric?"+query.Encode(), &lyricResp)
	if err != nil {
		return err
	}
	if lyricResp.NoLyric || lyricResp.Uncollected {
		return nil
	}
	if len(parseLRC(lyricResp.Lyric.Value)) > 0 {
		result.SyncedLyrics = lyricResp.Lyric.Value
	} else {
		result.PlainLyrics = lyricResp.Lyric.Value
	}
	return nil
}

func (p *fallbackLyricsProvider) Search(req lyricsSearchRequest) (fetchedLyrics, error) {
	var lastErr error
	completed := 0
	for _, provider := range p.providers {
		result, err := provider.Search(req)
		if err != nil {
			lastErr = err
			continue
		}
		completed++
		if lines, _ := lyricsLinesForResult(result); len(lines) > 0 {
			return result, nil
		}
	}
	if completed < len(p.providers) && lastErr != nil {
		return fetchedLyrics{}, lastErr
	}
	return fetchedLyrics{}, nil
}

func (p *fallbackLyricsProvider) SearchCandidates(req lyricsSearchRequest, limit int) ([]fetchedLyrics, error) {
	results := make([]fetchedLyrics, 0)
	seen := make(map[string]bool)
	var lastErr error
	completed := 0
	for _, provider := range p.providers {
		candidateProvider, ok := provider.(LyricsCandidateProvider)
		if !ok {
			continue
		}
		fetched, err := candidateProvider.SearchCandidates(req, limit)
		if err != nil {
			lastErr = err
			continue
		}
		completed++
		for _, result := range fetched {
			key := lyricsResultKey(result)
			if !seen[key] {
				seen[key] = true
				results = append(results, result)
			}
		}
	}
	if len(results) == 0 && completed < len(p.providers) && lastErr != nil {
		return nil, lastErr
	}
	rankFetchedLyrics(results, req)
	return limitFetchedLyrics(results, limit), nil
}

func getLyricsJSON(client *http.Client, requestURL string, target any) (int, error) {
	httpReq, err := http.NewRequest(http.MethodGet, requestURL, nil)
	if err != nil {
		return 0, err
	}
	setLyricsRequestHeaders(httpReq)
	resp, err := client.Do(httpReq)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return resp.StatusCode, fmt.Errorf("lyrics provider status %d", resp.StatusCode)
	}
	return resp.StatusCode, decodeLyricsJSON(resp.Body, target)
}

func doLyricsJSON(client *http.Client, httpReq *http.Request, target any) error {
	resp, err := client.Do(httpReq)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("lyrics provider status %d", resp.StatusCode)
	}
	return decodeLyricsJSON(resp.Body, target)
}

func decodeLyricsJSON(reader io.Reader, target any) error {
	body, err := io.ReadAll(io.LimitReader(reader, 2*1024*1024))
	if err != nil {
		return err
	}
	return json.Unmarshal(body, target)
}

func setLyricsRequestHeaders(req *http.Request) {
	req.Header.Set("User-Agent", "private-radio-mini-player/1.0")
	req.Header.Set("Accept", "application/json")
	req.Header.Set("Referer", "https://music.163.com/")
}

func parseLRC(value string) []lyricsLine {
	lines := make([]lyricsLine, 0)
	for _, rawLine := range strings.Split(value, "\n") {
		matches := lrcTimestampPattern.FindAllStringSubmatch(rawLine, -1)
		if len(matches) == 0 {
			continue
		}
		text := strings.TrimSpace(lrcTimestampPattern.ReplaceAllString(rawLine, ""))
		if text == "" {
			continue
		}
		for _, match := range matches {
			lines = append(lines, lyricsLine{
				TimeMS: parseLRCTimestamp(match),
				Text:   text,
			})
		}
	}
	sort.SliceStable(lines, func(i, j int) bool {
		return lines[i].TimeMS < lines[j].TimeMS
	})
	return lines
}

func parsePlainLyrics(value string) []lyricsLine {
	lines := make([]lyricsLine, 0)
	normalized := strings.ReplaceAll(value, "\r\n", "\n")
	normalized = strings.ReplaceAll(normalized, "\r", "\n")
	for _, rawLine := range strings.Split(normalized, "\n") {
		text := strings.TrimSpace(rawLine)
		if text == "" {
			continue
		}
		lines = append(lines, lyricsLine{TimeMS: 0, Text: text})
	}
	return lines
}

func lyricsLinesForResult(result fetchedLyrics) ([]lyricsLine, string) {
	if lines := parseLRC(result.SyncedLyrics); len(lines) > 0 {
		return lines, "synced"
	}
	if lines := parsePlainLyrics(result.PlainLyrics); len(lines) > 0 {
		return lines, "plain"
	}
	return nil, ""
}

func parseLRCTimestamp(match []string) int {
	minutes, _ := strconv.Atoi(match[1])
	seconds, _ := strconv.Atoi(match[2])
	fraction := 0
	if len(match) > 3 && match[3] != "" {
		raw := match[3]
		for len(raw) < 3 {
			raw += "0"
		}
		if len(raw) > 3 {
			raw = raw[:3]
		}
		fraction, _ = strconv.Atoi(raw)
	}
	return minutes*60*1000 + seconds*1000 + fraction
}

func normalizeLyricsRequest(req lyricsSearchRequest) lyricsSearchRequest {
	req.Query = strings.TrimSpace(req.Query)
	req.Title = strings.TrimSpace(req.Title)
	req.Artist = strings.TrimSpace(req.Artist)
	req.Album = strings.TrimSpace(req.Album)
	return req
}

func normalizedLyricsSearchRequest(req lyricsSearchRequest) lyricsSearchRequest {
	req = normalizeLyricsRequest(req)
	if req.Query != "" {
		req.Query = normalizeLyricsSearchText(req.Query)
		return req
	}
	req.Title = normalizeLyricsSearchText(req.Title)
	req.Artist = normalizeLyricsArtist(req.Artist)
	return req
}

func normalizeLyricsSearchText(value string) string {
	value = strings.TrimSpace(value)
	for {
		next := lyricsVersionSuffixPattern.ReplaceAllString(value, "")
		next = lyricsDashSuffixPattern.ReplaceAllString(next, "")
		next = strings.TrimSpace(next)
		if next == value {
			return next
		}
		value = next
	}
}

func normalizeLyricsArtist(value string) string {
	value = strings.TrimSpace(value)
	for _, separator := range []string{" feat. ", " feat ", " ft. ", " ft ", "、", ",", "，", " & "} {
		if index := strings.Index(strings.ToLower(value), separator); index > 0 {
			return strings.TrimSpace(value[:index])
		}
	}
	return value
}

func lyricsSearchQueries(req lyricsSearchRequest) []string {
	original := lyricsFuzzyQuery(req)
	if original == "" {
		return nil
	}
	queries := []string{original}
	normalized := lyricsFuzzyQuery(normalizedLyricsSearchRequest(req))
	if normalized != "" && !strings.EqualFold(normalized, original) {
		queries = append(queries, normalized)
	}
	return queries
}

func lyricsFuzzyQuery(req lyricsSearchRequest) string {
	if req.Query != "" {
		return req.Query
	}
	parts := make([]string, 0, 2)
	if req.Title != "" {
		parts = append(parts, req.Title)
	}
	if req.Artist != "" {
		parts = append(parts, req.Artist)
	}
	return strings.Join(parts, " ")
}

func buildLyricsCandidatesResponse(results []fetchedLyrics, limit int) lyricsSearchResponse {
	syncedCandidates := make([]lyricsCandidate, 0, len(results))
	plainCandidates := make([]lyricsCandidate, 0, len(results))
	for _, result := range results {
		lines, searchMode := lyricsLinesForResult(result)
		if len(lines) == 0 {
			continue
		}
		candidate := lyricsCandidate{
			ID:         lyricsCandidateID(result),
			Provider:   defaultLyricsString(result.Provider, "unknown"),
			SearchMode: searchMode,
			Track: lyricsTrack{
				Title:  result.TrackName,
				Artist: result.ArtistName,
				Album:  result.AlbumName,
			},
			DurationSeconds: result.Duration,
			Lines:           lines,
		}
		if searchMode == "synced" {
			syncedCandidates = append(syncedCandidates, candidate)
		} else {
			plainCandidates = append(plainCandidates, candidate)
		}
	}
	candidates := syncedCandidates
	if len(candidates) == 0 {
		candidates = plainCandidates
	}
	if len(candidates) > limit {
		candidates = candidates[:limit]
	}
	resp := lyricsSearchResponse{
		Status:     "ok",
		Provider:   "multi",
		Candidates: candidates,
	}
	if len(candidates) == 0 {
		resp.Status = "no_lyrics"
		resp.Message = "当前没有可以同步的歌词。"
	}
	return resp
}

func limitFetchedLyrics(results []fetchedLyrics, limit int) []fetchedLyrics {
	if limit > 0 && len(results) > limit {
		return results[:limit]
	}
	return results
}

func fetchedLyricsFromLRCLibResult(result lrclibSearchResult) fetchedLyrics {
	id := ""
	if result.ID > 0 {
		id = strconv.Itoa(result.ID)
	}
	return fetchedLyrics{
		Provider:     "lrclib",
		ID:           id,
		TrackName:    result.TrackName,
		ArtistName:   result.ArtistName,
		AlbumName:    result.AlbumName,
		Duration:     result.Duration,
		SyncedLyrics: result.SyncedLyrics,
		PlainLyrics:  result.PlainLyrics,
	}
}

func maxLyricsSearchLimit(limit int) int {
	if limit <= 0 {
		return 8
	}
	if limit < 8 {
		return 8
	}
	if limit > 12 {
		return 12
	}
	return limit
}

func lyricsResultKey(result fetchedLyrics) string {
	if result.ID != "" {
		return result.Provider + ":" + result.ID
	}
	return strings.Join([]string{
		canonicalLyricsText(result.TrackName),
		canonicalLyricsText(result.ArtistName),
		canonicalLyricsText(result.AlbumName),
	}, "\x00")
}

func rankFetchedLyrics(results []fetchedLyrics, req lyricsSearchRequest) {
	sort.SliceStable(results, func(i, j int) bool {
		return lyricsMatchScore(results[i], req) > lyricsMatchScore(results[j], req)
	})
}

func lyricsMatchScore(result fetchedLyrics, req lyricsSearchRequest) int {
	if req.Title == "" && req.Artist == "" {
		return 0
	}
	score := lyricsTextMatchScore(result.TrackName, req.Title, 60, 25)
	score += lyricsTextMatchScore(result.ArtistName, req.Artist, 40, 18)
	score += lyricsTextMatchScore(result.AlbumName, req.Album, 12, 5)
	if req.DurationSeconds > 0 && result.Duration > 0 {
		delta := result.Duration - req.DurationSeconds
		if delta < 0 {
			delta = -delta
		}
		switch {
		case delta <= 2:
			score += 30
		case delta <= 5:
			score += 20
		case delta <= 10:
			score += 10
		}
	}
	if len(parseLRC(result.SyncedLyrics)) > 0 {
		score += 5
	}
	return score
}

func lyricsTextMatchScore(actual, expected string, exactScore, containsScore int) int {
	if expected == "" {
		return 0
	}
	actualKey := canonicalLyricsText(actual)
	expectedKey := canonicalLyricsText(normalizeLyricsSearchText(expected))
	if actualKey == "" || expectedKey == "" {
		return 0
	}
	if actualKey == expectedKey {
		return exactScore
	}
	if strings.Contains(actualKey, expectedKey) || strings.Contains(expectedKey, actualKey) {
		return containsScore
	}
	return 0
}

func canonicalLyricsText(value string) string {
	value = strings.ToLower(normalizeLyricsSearchText(value))
	replacer := strings.NewReplacer(
		" ", "", "\t", "", "·", "", ".", "", "-", "", "_", "",
		"/", "", "\\", "", "'", "", "’", "", "（", "(", "）", ")",
	)
	return replacer.Replace(value)
}

func lyricsCandidateID(result fetchedLyrics) string {
	if result.ID != "" {
		return result.ID
	}
	identity := strings.ToLower(strings.Join([]string{
		result.TrackName,
		result.ArtistName,
		result.AlbumName,
		result.SyncedLyrics,
	}, "\x00"))
	sum := sha1.Sum([]byte(identity))
	return hex.EncodeToString(sum[:])
}

func lyricsCacheKey(req lyricsSearchRequest) string {
	if req.Query != "" {
		sum := sha1.Sum([]byte("query\x00" + strings.ToLower(req.Query)))
		return hex.EncodeToString(sum[:])
	}
	identity := strings.ToLower(strings.Join([]string{
		req.Title,
		req.Artist,
		req.Album,
		strconv.Itoa(int(req.DurationSeconds)),
	}, "\x00"))
	sum := sha1.Sum([]byte(identity))
	return hex.EncodeToString(sum[:])
}

func (s *LyricsService) cachePath(cacheKey string) string {
	return filepath.Join(s.rootDir, "lyrics-cache", cacheKey+".json")
}

func (s *LyricsService) readCache(cacheKey string) (lyricsResponse, bool) {
	var resp lyricsResponse
	bytes, err := os.ReadFile(s.cachePath(cacheKey))
	if err != nil {
		return resp, false
	}
	if err := json.Unmarshal(bytes, &resp); err != nil {
		return lyricsResponse{}, false
	}
	if resp.Status == "error" || resp.Message == "歌词搜索暂时不可用" {
		return lyricsResponse{}, false
	}
	if resp.Status == "no_lyrics" {
		// Older misses only queried LRCLIB. Retry them immediately now that the
		// application has multiple providers instead of preserving a stale miss.
		if resp.Provider != "multi" {
			return lyricsResponse{}, false
		}
		cachedAt, err := time.Parse(time.RFC3339, resp.CachedAt)
		if err != nil || time.Since(cachedAt) >= 24*time.Hour {
			return lyricsResponse{}, false
		}
	}
	return resp, true
}

func (s *LyricsService) writeCache(resp lyricsResponse) error {
	if resp.CacheKey == "" {
		return nil
	}
	dir := filepath.Join(s.rootDir, "lyrics-cache")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	bytes, err := json.MarshalIndent(resp, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(s.cachePath(resp.CacheKey), bytes, 0o644)
}

func noLyricsResponse(req lyricsSearchRequest, cacheKey, message string) lyricsResponse {
	return lyricsResponse{
		Status:   "no_lyrics",
		Source:   "remote",
		Provider: "multi",
		CacheKey: cacheKey,
		Track: lyricsTrack{
			Title:  defaultLyricsString(req.Title, req.Query),
			Artist: req.Artist,
			Album:  req.Album,
		},
		Lines:    []lyricsLine{},
		Message:  message,
		CachedAt: time.Now().Format(time.RFC3339),
	}
}

func lyricsErrorResponse(req lyricsSearchRequest, cacheKey, message string) lyricsResponse {
	return lyricsResponse{
		Status:   "error",
		Source:   "remote",
		Provider: "lrclib",
		CacheKey: cacheKey,
		Track: lyricsTrack{
			Title:  defaultLyricsString(req.Title, req.Query),
			Artist: req.Artist,
			Album:  req.Album,
		},
		Lines:   []lyricsLine{},
		Message: message,
	}
}

func defaultLyricsString(value, fallback string) string {
	if strings.TrimSpace(value) == "" {
		return fallback
	}
	return value
}
