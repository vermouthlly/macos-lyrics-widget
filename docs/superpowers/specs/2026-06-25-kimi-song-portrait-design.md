# Kimi Song Portrait Design

## Goal

Replace the lower Kimi text block with a compact "song portrait" that helps the user quickly feel the current song's character and the artist's relevant background, while leaving the upper player UI unchanged.

## Product Shape

The lower panel should no longer present one long paragraph as the primary UI. It should show:

- A short headline describing the song's main listening impression.
- Two or three concrete observations about the song, such as voice, emotion, arrangement, lyrics, or listening posture.
- One artist background anchor that is relevant to this song, not a generic biography.
- A small accent word such as `近`, `冷`, `亮`, or `轻`, used as a visual cue.

The copy should avoid tag piles. Labels such as `声音`, `情绪`, and `听法` are allowed only as section names; the substance must be sentence-level observations.

## Non-Goals

- Do not change the upper player, weather strip, transport controls, or lyrics panel layout.
- Do not build a full artist encyclopedia.
- Do not expose raw model errors in the UI.
- Do not remove `recommendationText`; keep it as compatibility and fallback data.

## Data Contract

Add a structured field to `stationIssue`:

```json
{
  "songPortrait": {
    "accent": "近",
    "headline": "这首歌像把自嘲说得很轻，听起来不锋利，但每句都有一点钝钝的疼。",
    "observations": [
      {"label": "声音", "text": "人声贴得很近，重点不是炫技，而是把脆弱感压低说出来。"},
      {"label": "情绪", "text": "不是大哭型情歌，更像一种想被懂但还保持体面的状态。"},
      {"label": "听法", "text": "适合安静地听，先让它在背景里慢慢浮起来。"}
    ],
    "artist": {
      "name": "林宥嘉",
      "insight": "他的辨识度在于细腻、内收的叙事感。比起把情绪唱满，他更擅长让一句歌像一段没说完的话。"
    }
  }
}
```

Compatibility rules:

- Missing `songPortrait` must decode safely on macOS and use a local fallback portrait.
- `recommendationText` remains available for old UI states, streaming updates, and logs.
- Streaming DJ comment can continue to update `recommendationText` without replacing the existing portrait.

## Backend Design

Add Go structs for `songPortrait`, `songPortraitObservation`, and `songPortraitArtist`.

Build a deterministic fallback portrait from `contextSnapshot.ListeningSnapshot.CurrentTrack` and the existing fallback `recommendationText`. This ensures the panel is always populated when a current song exists.

For synchronous Kimi calls, request a strict JSON object containing both `recommendationText` and `songPortrait`. Parse and sanitize the model output. If parsing fails, keep the old text behavior and fallback portrait.

Keep the stream endpoint text-first. Do not stream JSON into the UI. When text streaming updates arrive, update only `recommendationText`; keep the portrait from session creation.

## Frontend Design

Add Swift models mirroring the backend `songPortrait` shape.

Replace `KimiCommentPanel` with `SongPortraitPanel` in the lower area. The panel should render:

- Header: `SONG PORTRAIT`, track title/artist, and accent word.
- Main headline as the visual anchor.
- Observation rows with small section labels and one short sentence each.
- Artist info block separated by a subtle divider.

Fallback behavior:

- Loading: show the existing loading copy, but inside the new panel shell.
- Missing portrait: derive a local fallback from `recommendationText` and current track.
- Missing artist insight: show a concise sentence using the artist name rather than an empty block.

## Testing

Go tests:

- `stationIssue` includes fallback `songPortrait` when no Kimi commenter exists.
- Kimi JSON output populates `recommendationText` and `songPortrait`.
- Invalid Kimi output falls back without exposing parse errors.

Swift tests:

- `StationIssue` decodes `songPortrait`.
- Missing `songPortrait` does not break old payloads.
- `buildMiniRecommendations` returns a usable portrait.
- Streaming text updates preserve the existing portrait.

Manual verification:

- `go test ./...`
- `swift test --package-path desktop/macos`
- `./script/build_and_run.sh --verify`

## Open Decision

The first implementation should ship the compact default view only. A later pass can add an expand control for more artist context if the compact version feels too sparse.
