package agent

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestLyricsFetchParseAndCache(t *testing.T) {
	provider := &coreLyricsProvider{result: fetchedLyrics{
		TrackName:    "Sucker For Love",
		ArtistName:   "Robyn",
		AlbumName:    "Body Talk",
		SyncedLyrics: "[00:01.00]First line\n[00:04.25]Second line\n[00:07.50]Third line",
	}}
	service := NewLyricsService(t.TempDir(), provider)
	request := lyricsSearchRequest{Title: "Sucker For Love", Artist: "Robyn", Album: "Body Talk", DurationSeconds: 215}

	first, err := service.Load(request)
	if err != nil {
		t.Fatalf("load remote lyrics: %v", err)
	}
	if first.Status != "ok" || first.Source != "remote" || len(first.Lines) != 3 {
		t.Fatalf("expected parsed remote lyrics, got %+v", first)
	}
	if first.Lines[1].TimeMS != 4250 || first.Lines[1].Text != "Second line" {
		t.Fatalf("expected timestamped second line, got %+v", first.Lines[1])
	}

	second, err := service.Load(request)
	if err != nil {
		t.Fatalf("load cached lyrics: %v", err)
	}
	if second.Source != "cache" || provider.calls != 1 {
		t.Fatalf("expected cache hit without another provider call, source=%q calls=%d", second.Source, provider.calls)
	}

	manual := lyricsCandidate{
		Source:     "netease",
		SearchMode: "synced",
		Track:      lyricsTrack{Title: "Sucker For Love", Artist: "Robyn", Album: "Body Talk"},
		Lines:      []lyricsLine{{TimeMS: 2_000, Text: "Correct manual line"}},
	}
	if _, err := service.SaveSelection(request, manual); err != nil {
		t.Fatalf("save manual lyrics: %v", err)
	}
	overridden, err := service.Load(request)
	if err != nil {
		t.Fatalf("load overridden lyrics: %v", err)
	}
	if overridden.Source != "cache" || len(overridden.Lines) != 1 || overridden.Lines[0].Text != "Correct manual line" || provider.calls != 1 {
		t.Fatalf("expected manual lyrics to overwrite automatic cache, got %+v calls=%d", overridden, provider.calls)
	}
}

func TestLRCLibUsesExactTrackSignatureFirst(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/get" {
			t.Fatalf("expected exact lookup, got %s", request.URL.Path)
		}
		if request.URL.Query().Get("track_name") != "Test Song" || request.URL.Query().Get("duration") != "201" {
			t.Fatalf("unexpected exact query: %s", request.URL.RawQuery)
		}
		writer.Header().Set("Content-Type", "application/json")
		fmt.Fprint(writer, `{"id":7,"trackName":"Test Song","artistName":"Test Artist","albumName":"Test Album","duration":201,"syncedLyrics":"[00:01.00]line"}`)
	}))
	defer server.Close()

	provider := &lrclibProvider{client: server.Client(), baseURL: server.URL}
	result, err := provider.Search(lyricsSearchRequest{
		Title: "Test Song", Artist: "Test Artist", Album: "Test Album", DurationSeconds: 200.6,
	})
	if err != nil {
		t.Fatalf("exact lyrics search: %v", err)
	}
	if result.Provider != "lrclib" || result.ID != "7" {
		t.Fatalf("unexpected exact result: %+v", result)
	}
}

func TestNeteaseFallbackNormalizesSearchAndLoadsLyrics(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "application/json")
		switch request.URL.Path {
		case "/search/get/web":
			if err := request.ParseForm(); err != nil {
				t.Fatalf("parse search form: %v", err)
			}
			if request.Form.Get("s") != "Test Song Test Artist" {
				t.Fatalf("expected normalized search, got %q", request.Form.Get("s"))
			}
			fmt.Fprint(writer, `{"result":{"songs":[{"id":9,"name":"Test Song","artists":[{"name":"Test Artist"}],"album":{"name":"Album"},"duration":200000}]}}`)
		case "/song/lyric":
			if request.URL.Query().Get("id") != "9" {
				t.Fatalf("unexpected lyric id: %s", request.URL.RawQuery)
			}
			fmt.Fprint(writer, `{"lrc":{"lyric":"[00:02.00]netease line"}}`)
		default:
			http.NotFound(writer, request)
		}
	}))
	defer server.Close()

	provider := &neteaseLyricsProvider{client: server.Client(), baseURL: server.URL}
	result, err := provider.Search(lyricsSearchRequest{
		Title: "Test Song - Live", Artist: "Test Artist", DurationSeconds: 200,
	})
	if err != nil {
		t.Fatalf("netease lyrics search: %v", err)
	}
	if result.Provider != "netease" || len(parseLRC(result.SyncedLyrics)) != 1 {
		t.Fatalf("unexpected netease result: %+v", result)
	}
}

func TestNoLyricsCacheExpiresAndLegacyMissRetries(t *testing.T) {
	provider := &coreLyricsProvider{result: fetchedLyrics{
		Provider: "netease", TrackName: "Found", ArtistName: "Artist", SyncedLyrics: "[00:01.00]found",
	}}
	service := NewLyricsService(t.TempDir(), provider)
	req := lyricsSearchRequest{Title: "Found", Artist: "Artist"}
	cacheKey := lyricsCacheKey(req)

	recent := noLyricsResponse(req, cacheKey, "missing")
	recent.CachedAt = time.Now().Format(time.RFC3339)
	if err := service.writeCache(recent); err != nil {
		t.Fatalf("write recent miss: %v", err)
	}
	if _, err := service.Load(req); err != nil {
		t.Fatalf("load recent miss: %v", err)
	}
	if provider.calls != 0 {
		t.Fatalf("expected recent multi-provider miss to stay cached, calls=%d", provider.calls)
	}

	recent.Provider = "lrclib"
	if err := service.writeCache(recent); err != nil {
		t.Fatalf("write legacy miss: %v", err)
	}
	result, err := service.Load(req)
	if err != nil {
		t.Fatalf("retry legacy miss: %v", err)
	}
	if provider.calls != 1 || result.Status != "ok" {
		t.Fatalf("expected legacy miss retry, calls=%d result=%+v", provider.calls, result)
	}
}

type coreLyricsProvider struct {
	result fetchedLyrics
	calls  int
}

func (p *coreLyricsProvider) Search(lyricsSearchRequest) (fetchedLyrics, error) {
	p.calls++
	return p.result, nil
}
