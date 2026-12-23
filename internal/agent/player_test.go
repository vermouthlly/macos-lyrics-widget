package agent

import (
	"strings"
	"testing"
)

func TestAppleMusicStateParsing(t *testing.T) {
	state := playerStateResponse{PlayerState: "stopped"}
	artwork := []byte{0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a}

	applyAppleMusicStateOutput(&state, "playing|||Same Old Song|||Lila Drew|||Same Old Song - Single|||B2D022E670551F23|||252.0|||65.67|||1", artwork)

	if state.PlayerState != "playing" || state.CurrentTrack == nil {
		t.Fatalf("expected parsed playing track, got %+v", state)
	}
	if state.CurrentTrack.DurationMS != 252000 || state.PositionMS != 65670 {
		t.Fatalf("expected parsed timing, got track=%+v position=%d", state.CurrentTrack, state.PositionMS)
	}
	if !strings.HasPrefix(state.CurrentTrack.ArtworkDataURL, "data:image/png;base64,") {
		t.Fatalf("expected artwork data URL, got %q", state.CurrentTrack.ArtworkDataURL)
	}

	applyAppleMusicStateOutput(&state, "stopped|||||||||||||||0|||0|||0", nil)
	if state.PlayerState != "stopped" || state.CurrentTrack != nil {
		t.Fatalf("expected stopped state without a track, got %+v", state)
	}
}
