package agent

import (
	"bytes"
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"
)

type MusicController interface {
	State() (playerStateResponse, error)
	Pause() error
	Resume() error
	Previous() error
	Restart() error
	PlayPause() error
	Next() error
	PlayPersistentID(persistentID string) (*resolvedTrack, error)
	SearchAndPlay(query string) (searchPlaybackResult, error)
	Capabilities() controllerCapabilities
}

type controllerCapabilities struct {
	AutomationAvailable    bool `json:"automationAvailable"`
	AccessibilityAvailable bool `json:"accessibilityAvailable"`
}

type resolvedTrack struct {
	Title          string `json:"title"`
	Artist         string `json:"artist"`
	Album          string `json:"album"`
	PersistentID   string `json:"persistentId,omitempty"`
	DurationMS     int    `json:"durationMs,omitempty"`
	ArtworkDataURL string `json:"artworkDataUrl,omitempty"`
}

type playerPlayRequest struct {
	QueueItemID         string `json:"queueItemId"`
	Title               string `json:"title"`
	Artist              string `json:"artist"`
	Album               string `json:"album"`
	PersistentID        string `json:"persistentId"`
	AllowSearchFallback bool   `json:"allowSearchFallback"`
}

type playerPlayResponse struct {
	Status        string         `json:"status"`
	Resolution    string         `json:"resolution,omitempty"`
	ResolvedTrack *resolvedTrack `json:"resolvedTrack,omitempty"`
	SearchQuery   string         `json:"searchQuery,omitempty"`
	Message       string         `json:"message"`
}

type playerStateResponse struct {
	AppRunning             bool                `json:"appRunning"`
	PlayerState            string              `json:"playerState"`
	CurrentTrack           *resolvedTrack      `json:"currentTrack,omitempty"`
	PositionMS             int                 `json:"positionMs,omitempty"`
	LastResolution         *playerPlayResponse `json:"lastResolution,omitempty"`
	AutomationAvailable    bool                `json:"automationAvailable"`
	AccessibilityAvailable bool                `json:"accessibilityAvailable"`
}

type searchPlaybackResult struct {
	Resolution    string
	SearchQuery   string
	ResolvedTrack *resolvedTrack
	Message       string
}

type lastResolutionProvider interface {
	LastResolution() *playerPlayResponse
}

type artworkOptionalStateProvider interface {
	StateWithOptions(includeArtwork bool) (playerStateResponse, error)
}

type osascriptMusicController struct {
	mu                   sync.Mutex
	accessibilityChecked time.Time
	accessibilityOK      bool
	cachedArtworkKey     string
	cachedArtworkDataURL string
}

func newOSAScriptMusicController() MusicController {
	return &osascriptMusicController{}
}

func (c *osascriptMusicController) Capabilities() controllerCapabilities {
	return controllerCapabilities{
		AutomationAvailable:    true,
		AccessibilityAvailable: c.cachedAccessibilityAvailable(),
	}
}

func (c *osascriptMusicController) cachedAccessibilityAvailable() bool {
	c.mu.Lock()
	if !c.accessibilityChecked.IsZero() && time.Since(c.accessibilityChecked) < 30*time.Second {
		ok := c.accessibilityOK
		c.mu.Unlock()
		return ok
	}
	c.mu.Unlock()

	ok := probeAccessibilityAvailable()
	c.mu.Lock()
	c.accessibilityChecked = time.Now()
	c.accessibilityOK = ok
	c.mu.Unlock()
	return ok
}

func (c *osascriptMusicController) State() (playerStateResponse, error) {
	return c.StateWithOptions(true)
}

func (c *osascriptMusicController) StateWithOptions(includeArtwork bool) (playerStateResponse, error) {
	capabilities := c.Capabilities()
	state := playerStateResponse{
		AppRunning:             processRunning("Music"),
		PlayerState:            "stopped",
		AutomationAvailable:    capabilities.AutomationAvailable,
		AccessibilityAvailable: capabilities.AccessibilityAvailable,
	}
	if !state.AppRunning {
		return state, nil
	}

	c.mu.Lock()
	cachedKey := c.cachedArtworkKey
	cachedDataURL := c.cachedArtworkDataURL
	c.mu.Unlock()

	artworkPath := ""
	if includeArtwork {
		if artworkFile, createErr := os.CreateTemp("", "private-radio-artwork-*.bin"); createErr == nil {
			artworkPath = artworkFile.Name()
			_ = artworkFile.Close()
			defer os.Remove(artworkPath)
		}
	}

	output, err := runAppleScriptWithArgs([]string{
		`on run argv`,
		`set artworkPath to item 1 of argv`,
		`set cachedTrackKey to item 2 of argv`,
		`tell application "Music"`,
		`set currentState to (player state as text)`,
		`set trackName to ""`,
		`set trackArtist to ""`,
		`set trackAlbum to ""`,
		`set trackPID to ""`,
		`set trackDuration to 0`,
		`set playerPos to 0`,
		`set wroteArtwork to "0"`,
		`if currentState is not "stopped" then`,
		`repeat 2 times`,
		`set trackName to ""`,
		`set trackArtist to ""`,
		`set trackAlbum to ""`,
		`set trackPID to ""`,
		`set trackPIDAfter to ""`,
		`set trackDuration to 0`,
		`set playerPos to 0`,
		`try`,
		`set currentTrackRef to current track`,
		`try`,
		`set trackPID to (persistent ID of currentTrackRef as text)`,
		`end try`,
		`try`,
		`set trackName to (name of currentTrackRef as text)`,
		`end try`,
		`try`,
		`set trackArtist to (artist of currentTrackRef as text)`,
		`end try`,
		`try`,
		`set trackAlbum to (album of currentTrackRef as text)`,
		`end try`,
		`try`,
		`set trackDuration to (duration of currentTrackRef)`,
		`end try`,
		`try`,
		`set playerPos to player position`,
		`end try`,
		`try`,
		`set trackPIDAfter to (persistent ID of current track as text)`,
		`end try`,
		`if trackPID is "" or trackPIDAfter is "" or trackPID is trackPIDAfter then`,
		`exit repeat`,
		`end if`,
		`end try`,
		`end repeat`,
		`set currentTrackKey to trackPID & "|||" & trackName & "|||" & trackArtist`,
		`if artworkPath is not "" then`,
		`if cachedTrackKey is not "" and currentTrackKey is cachedTrackKey then`,
		`set wroteArtwork to "cached"`,
		`else`,
		`try`,
		`set currentTrackRef to current track`,
		`if (count of artworks of currentTrackRef) > 0 then`,
		`set artData to raw data of artwork 1 of currentTrackRef`,
		`set fileRef to open for access (POSIX file artworkPath) with write permission`,
		`set eof fileRef to 0`,
		`write artData to fileRef`,
		`close access fileRef`,
		`set wroteArtwork to "1"`,
		`end if`,
		`on error`,
		`try`,
		`close access (POSIX file artworkPath)`,
		`end try`,
		`end try`,
		`end if`,
		`end if`,
		`end if`,
		`return currentState & "|||" & trackName & "|||" & trackArtist & "|||" & trackAlbum & "|||" & trackPID & "|||" & trackDuration & "|||" & playerPos & "|||" & wroteArtwork`,
		`end tell`,
		`end run`,
	}, artworkPath, cachedKey)
	if err != nil {
		state.AutomationAvailable = false
		state.PlayerState = "unknown"
		return state, err
	}

	var artworkData []byte
	if artworkPath != "" {
		artworkData, _ = os.ReadFile(artworkPath)
	}
	applyAppleMusicStateOutput(&state, output, artworkData)
	if state.CurrentTrack != nil {
		trackKey := artworkCacheKey(state.CurrentTrack)
		parts := strings.SplitN(strings.TrimSpace(output), "|||", 8)
		artworkFlag := ""
		if len(parts) >= 8 {
			artworkFlag = strings.TrimSpace(parts[7])
		}
		switch artworkFlag {
		case "1":
			c.mu.Lock()
			c.cachedArtworkKey = trackKey
			c.cachedArtworkDataURL = state.CurrentTrack.ArtworkDataURL
			c.mu.Unlock()
		case "cached":
			if includeArtwork && trackKey == cachedKey {
				state.CurrentTrack.ArtworkDataURL = cachedDataURL
			}
		default:
			if includeArtwork && trackKey != cachedKey {
				c.mu.Lock()
				c.cachedArtworkKey = ""
				c.cachedArtworkDataURL = ""
				c.mu.Unlock()
			}
		}
		if !includeArtwork {
			state.CurrentTrack.ArtworkDataURL = ""
		}
	}

	return state, nil
}

func artworkCacheKey(track *resolvedTrack) string {
	if track == nil {
		return ""
	}
	return track.PersistentID + "|||" + track.Title + "|||" + track.Artist
}

func applyAppleMusicStateOutput(state *playerStateResponse, output string, artworkData []byte) {
	if state == nil {
		return
	}
	parts := strings.SplitN(strings.TrimSpace(output), "|||", 8)
	if len(parts) > 0 && strings.TrimSpace(parts[0]) != "" {
		state.PlayerState = strings.TrimSpace(parts[0])
	}
	if len(parts) >= 5 {
		track := &resolvedTrack{
			Title:        strings.TrimSpace(parts[1]),
			Artist:       strings.TrimSpace(parts[2]),
			Album:        strings.TrimSpace(parts[3]),
			PersistentID: strings.TrimSpace(parts[4]),
		}
		if len(parts) >= 6 {
			track.DurationMS = secondsStringToMilliseconds(parts[5])
		}
		if len(parts) >= 7 {
			state.PositionMS = secondsStringToMilliseconds(parts[6])
		}
		if len(parts) >= 8 && strings.TrimSpace(parts[7]) == "1" {
			track.ArtworkDataURL = artworkDataURL(artworkData)
		}
		state.CurrentTrack = track
		if state.CurrentTrack.Title == "" && state.CurrentTrack.Artist == "" && state.CurrentTrack.PersistentID == "" {
			state.CurrentTrack = nil
		}
	}
}

func secondsStringToMilliseconds(value string) int {
	seconds, err := strconv.ParseFloat(strings.TrimSpace(value), 64)
	if err != nil || seconds <= 0 {
		return 0
	}
	return int(seconds*1000 + 0.5)
}

func artworkDataURL(data []byte) string {
	if len(data) == 0 {
		return ""
	}
	contentType := http.DetectContentType(data)
	return "data:" + contentType + ";base64," + base64.StdEncoding.EncodeToString(data)
}

func (c *osascriptMusicController) Pause() error {
	_, err := runAppleScript([]string{`tell application "Music" to pause`})
	return err
}

func (c *osascriptMusicController) Resume() error {
	_, err := runAppleScript([]string{`tell application "Music" to play`})
	return err
}

func (c *osascriptMusicController) Previous() error {
	_, err := runAppleScript([]string{`tell application "Music" to previous track`})
	return err
}

func (c *osascriptMusicController) Restart() error {
	_, err := runAppleScript([]string{`tell application "Music" to set player position to 0`})
	return err
}

func (c *osascriptMusicController) PlayPause() error {
	_, err := runAppleScript([]string{`tell application "Music" to playpause`})
	return err
}

func (c *osascriptMusicController) Next() error {
	_, err := runAppleScript([]string{`tell application "Music" to next track`})
	return err
}

func (c *osascriptMusicController) PlayPersistentID(persistentID string) (*resolvedTrack, error) {
	if strings.TrimSpace(persistentID) == "" {
		return nil, errors.New("missing persistent ID")
	}

	output, err := runAppleScriptWithArgs([]string{
		`on run argv`,
		`set targetPID to item 1 of argv`,
		`tell application "Music"`,
		`set matchedTracks to (every track of library playlist 1 whose persistent ID is targetPID)`,
		`if (count of matchedTracks) is 0 then error "track not found"`,
		`set targetTrack to item 1 of matchedTracks`,
		`play targetTrack`,
		`return (name of targetTrack) & "|||" & (artist of targetTrack) & "|||" & (album of targetTrack) & "|||" & (persistent ID of targetTrack)`,
		`end tell`,
		`end run`,
	}, persistentID)
	if err != nil {
		return nil, err
	}

	parts := strings.SplitN(strings.TrimSpace(output), "|||", 4)
	track := &resolvedTrack{PersistentID: persistentID}
	if len(parts) == 4 {
		track.Title = strings.TrimSpace(parts[0])
		track.Artist = strings.TrimSpace(parts[1])
		track.Album = strings.TrimSpace(parts[2])
		track.PersistentID = strings.TrimSpace(parts[3])
	}
	return track, nil
}

func (c *osascriptMusicController) SearchAndPlay(query string) (searchPlaybackResult, error) {
	if strings.TrimSpace(query) == "" {
		return searchPlaybackResult{}, errors.New("missing search query")
	}

	capabilities := c.Capabilities()
	if !capabilities.AccessibilityAvailable {
		_ = c.activateMusic()
		return searchPlaybackResult{
			Resolution:  "search_results_opened",
			SearchQuery: query,
			Message:     "缺少辅助功能权限，已打开 Music，请手动完成搜索。",
		}, nil
	}

	_, err := runAppleScriptWithArgs([]string{
		`on run argv`,
		`set queryText to item 1 of argv`,
		`tell application "Music" to activate`,
		`delay 0.35`,
		`tell application "System Events"`,
		`keystroke "f" using {command down}`,
		`delay 0.2`,
		`keystroke queryText`,
		`delay 0.2`,
		`key code 36`,
		`delay 0.7`,
		`key code 125`,
		`delay 0.2`,
		`key code 36`,
		`end tell`,
		`end run`,
	}, query)
	if err != nil {
		return searchPlaybackResult{
			Resolution:  "search_results_opened",
			SearchQuery: query,
			Message:     "已打开 Music 搜索流程，但自动播放未完成。",
		}, nil
	}

	state, stateErr := c.State()
	if stateErr == nil && state.PlayerState == "playing" && state.CurrentTrack != nil {
		return searchPlaybackResult{
			Resolution:    "search_first_result_played",
			SearchQuery:   query,
			ResolvedTrack: state.CurrentTrack,
			Message:       "已尝试播放搜索结果中的首条歌曲。",
		}, nil
	}

	return searchPlaybackResult{
		Resolution:  "search_results_opened",
		SearchQuery: query,
		Message:     "已切到 Music 搜索结果页，请确认首条结果。",
	}, nil
}

func (c *osascriptMusicController) activateMusic() error {
	_, err := runAppleScript([]string{`tell application "Music" to activate`})
	return err
}

func runAppleScript(lines []string) (string, error) {
	return runAppleScriptWithArgs(lines)
}

func runAppleScriptWithArgs(lines []string, args ...string) (string, error) {
	commandArgs := make([]string, 0, len(lines)*2+len(args)+1)
	for _, line := range lines {
		commandArgs = append(commandArgs, "-e", line)
	}
	if len(args) > 0 {
		commandArgs = append(commandArgs, "--")
		commandArgs = append(commandArgs, args...)
	}

	cmd := exec.Command("osascript", commandArgs...)
	var stdout bytes.Buffer
	var stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		message := strings.TrimSpace(stderr.String())
		if message == "" {
			message = err.Error()
		}
		return "", fmt.Errorf("osascript: %s", message)
	}

	return strings.TrimSpace(stdout.String()), nil
}

func processRunning(name string) bool {
	return exec.Command("pgrep", "-x", name).Run() == nil
}

func probeAccessibilityAvailable() bool {
	output, err := runAppleScript([]string{
		`tell application "System Events"`,
		`return UI elements enabled`,
		`end tell`,
	})
	if err != nil {
		return false
	}
	return strings.EqualFold(strings.TrimSpace(output), "true")
}
