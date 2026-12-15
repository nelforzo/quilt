# Quilt — Specification

Version: 0.1 (proposed)
Status: Awaiting approval before implementation

## 1. Purpose

Quilt is a native macOS application that joins two or more video clips, in a user-defined order, into a single longer video. The user chooses the output resolution from a list derived from the source clips; the largest source resolution is the upper bound.

## 2. Scope

### 2.1 In scope (v1)

- Add local video files by file picker or drag and drop.
- Inspect each clip (duration, display resolution, frame rate, audio presence) and reject unsupported files.
- Order clips in a list; reorder, remove, and clear.
- Choose an output resolution from source-derived candidates, with the maximum source resolution selected by default.
- Stitch clips sequentially with hard cuts.
- Export to an MP4 file chosen by the user, with progress, cancellation, and completion actions.
- Native, single-window SwiftUI app. No menu-bar app, no CLI.

### 2.2 Out of scope (v1)

- Trimming, splitting, transitions, filters, crop-to-fill, speed changes.
- Titles, overlays, subtitles, background music, audio mixing or normalization.
- HDR/10-bit output; HDR sources are rejected (see § 5.3).
- Standard preset resolutions not present in the sources (e.g. offering 1080p when every source is 4K or 720p is not required).
- Project files or persistence across launches.
- Batch exports, App Store sandboxing, notarization, Intel builds, automatic updates.
- Editing in place or writing over a source file.

## 3. Terminology

- **Clip:** One source video file.
- **Display size:** Width × height of a clip after applying its rotation metadata, with both dimensions rounded down to even integers (minimum 2). This is what the user perceives as the clip's resolution.
- **Max canvas:** The display size with the largest pixel area among the current clips. Ties are broken by larger width, then by earliest position in the list. The max canvas defines the output orientation and the resolution ceiling.
- **Candidate:** A distinct resolution the user may select for the output.
- **Fit:** Scale uniformly to the largest size that fits inside the canvas, centered, with black bars filling the remaining area. Never crop or stretch.

## 4. User experience

### 4.1 Window

- Single window titled **Quilt**, minimum content size 720 × 480 pt.
- Empty state: a drop area with "Drop videos here" and an **Add Videos…** button.
- The window remains responsive while inspecting clips and while exporting.

### 4.2 Building the clip list

- **Add Videos…** (also File ▸ Add Videos…, ⌘O) opens a multi-select panel accepting movie files.
- Dragging files from Finder onto the window appends them to the list in the order provided.
- Non-video files and unreadable files are skipped; one alert lists each rejected filename and reason. Valid clips in the same operation are still added.
- Each list row shows: filename, duration, display size, frame rate, whether it has audio, a drag handle, and a remove button.
- Rows can be reordered by drag and drop. Context menu offers **Move Up**, **Move Down**, and **Remove** as accessible alternatives.
- Clips are inspected asynchronously; while inspection is in progress the row shows a progress indicator and Stitch is disabled.
- At least two valid clips are required to enable **Stitch Videos…**.
- A footer shows the clip count and total duration (sum of clip durations).
- **Clear** removes all clips. It is disabled while exporting.

### 4.3 Resolution selection

- A picker labeled **Resolution** lists the candidates (§ 6) in descending order by area.
- The first item is the max canvas, badged **Max**, and is selected by default.
- Each row displays `W × H`; known sizes also show a name: 3840×2160 "4K UHD", 2560×1440 "1440p", 1920×1080 "1080p", 1280×720 "720p", 854×480 "480p" (and the portrait swaps for 2160×3840, 1440×2560, 1080×1920, 720×1280, 480×854).
- When clips are added or removed, the current selection is kept if it is still a candidate; otherwise selection falls back to the max canvas.
- At least one candidate always exists once a valid clip is present.

### 4.4 Export flow

1. **Stitch Videos…** opens a save panel:
   - Default filename: `Stitched YYYY-MM-DD HH-mm-ss.mp4` (local time).
   - Default folder: Movies.
   - Allowed type: MP4. The `.mp4` extension is enforced.
2. Canceling the save panel returns to the list with no export.
3. Confirming starts the export to a hidden temporary file next to the destination: `.<output name>.partial.mp4`.
4. During export: progress bar with percentage, current clip indicator ("Clip 2 of 4"), and **Cancel**. Editing, adding, clearing, and starting another export are disabled.
5. On success: the temporary file is atomically moved to the destination (replacing an existing file only if the user confirmed replacement in the save panel). A completion panel shows filename, resolution, duration, and file size, with **Reveal in Finder**, **Play**, and **Done**.
6. On failure: the temporary file is deleted, the destination is left untouched, and an alert states the reason. The clips remain in the list for retry.
7. On cancel: the export is stopped, the temporary file is deleted, and the app returns to the editable list without an error alert.
8. Closing the window or quitting during export asks "Cancel export and quit?". Confirming cancels the export, deletes the temporary file, and quits.

## 5. Functional requirements

### 5.1 Supported inputs

- Containers: `.mov`, `.mp4`, `.m4v`, `.mpg`, `.mpeg`, `.avi`, `.mkv` — accepted if macOS AVFoundation can read them and they contain at least one video track.
- A clip must have a readable, non-empty video track with positive duration.
- The first video track is used. Additional video tracks are ignored.
- If an audio track exists, the first one is used; otherwise the clip contributes silence.
- Audio-only files, still images, and files without a readable video track are rejected.

### 5.2 Clip timing

- A clip's duration is the duration of its first video track; any leading offset is trimmed so every clip starts at zero.
- Its audio is taken from the same interval of the source timeline, then padded with silence or trimmed to match the video duration. A/V sync must not drift.
- Clip durations are kept at source precision; total output duration equals the sum of clip durations within one output frame.

### 5.3 Format and color

- Output is 8-bit SDR, Rec.709.
- SDR sources (8-bit or 10-bit) are accepted and converted to the output format.
- HDR sources (PQ or HLG transfer characteristics) are rejected with the reason "HDR video is not supported".
- Source rotation metadata must be applied so the output plays upright with no rotation metadata.

### 5.4 Output video

- Container: MP4.
- Video codec: H.264 (High profile preferred, Main as fallback), 8-bit 4:2:0, SDR Rec.709.
- Resolution: exactly the selected candidate, in pixels.
- Frame rate: the highest nominal frame rate among valid clips, capped at 60 fps. Fractional rates (29.97, 59.94) are preserved. If a source reports no usable rate, 30 fps is assumed for it. All clips are conformed to this single output rate; frames are duplicated or dropped as needed.
- Each clip is fitted into the canvas (§ 3) over a black background.
- Clips appear in list order, each exactly once, with hard cuts, contiguous timestamps, no gaps or overlaps, and a monotonic timeline starting at zero.
- Output frames are upright and have the exact selected dimensions.

### 5.5 Output audio

- AAC-LC, 48 kHz, stereo, approximately 192 kbps.
- Mono sources are played on both channels; sources with more than two channels are downmixed to stereo.
- Clips without audio produce silence for their full duration.
- Original levels are preserved. No normalization, crossfades, or mixing.
- The output has a single continuous audio track spanning the full video duration.

### 5.6 Metadata and file layout

- The file is playable in QuickTime Player, Safari, and standard H.264/AAC players.
- `moov` is placed at the start of the file when the exporter supports it (network-optimized MP4).
- No source metadata beyond what the encoder writes is copied into the output.

## 6. Resolution rules

For the current valid clips:

1. Compute each clip's display size.
2. **Max canvas** = display size with the largest area; tie → larger width; tie → earliest clip.
3. **Candidates** = every distinct display size `w × h` from the clips where `w ≤ maxCanvas.w` and `h ≤ maxCanvas.h`, plus the max canvas itself (deduplicated by exact dimensions).
4. Sort candidates by area descending, then width descending, then height descending.
5. The max canvas is always first. Nothing larger than the max canvas is ever offered, and no non-source preset resolution is invented.

The selected candidate becomes the output canvas. Every clip, including those with a different aspect ratio or smaller size, is fitted into it; smaller clips are scaled up when necessary. Clips that do not match the canvas aspect ratio get black bars.

### Examples

| Source display sizes (in list order) | Max canvas | Candidates (default first) |
|---|---|---|
| 3840×2160, 1920×1080, 1920×1080, 1280×720 | 3840×2160 | 3840×2160, 1920×1080, 1280×720 |
| 1920×1080, 1080×1920, 1280×720 | 1920×1080 (area tie with portrait; larger width wins) | 1920×1080, 1280×720 (portrait excluded: height exceeds max height) |
| 1080×1920, 1080×1920, 720×1280 | 1080×1920 | 1080×1920, 720×1280 |
| 1440×1080, 1280×720 | 1440×1080 | 1440×1080, 1280×720 |
| 1919×1079, 1280×720 | 1918×1078 | 1918×1078, 1280×720 |

## 7. Edge cases and errors

| Condition | Behavior |
|---|---|
| Fewer than two valid clips | Stitch disabled |
| Source unreadable, corrupt, or no video track | Rejected on add with reason |
| HDR source | Rejected on add with reason |
| Source file moved or deleted before export | Export fails with an error; partial output removed |
| Encoder failure or unsupported configuration | Export fails with an error; partial output removed |
| Insufficient disk space | Export fails with an error; partial output removed |
| Destination is not writable | Export fails before encoding starts |
| User cancels save panel | No export |
| User cancels export | Partial output removed, idle state restored |
| Output filename collision | Save panel handles confirmation; an existing destination is never modified until success |
| Source clip has no audio | Its segment is silent |
| Clip has rotation metadata | Display size and rendered output are upright |
| Clip dimensions are odd | Rounded down to even for display size and candidates |
| App quits during export | Prompt to cancel; no partial file left behind |

## 8. Technical design

### 8.1 Platform and build

- Swift 6 toolchain, SwiftPM executable product named `Quilt`, macOS deployment target 14.0, Apple Silicon (`arm64`).
- Frameworks: SwiftUI, AppKit, AVFoundation, CoreMedia, CoreVideo, UniformTypeIdentifiers. No third-party packages and no bundled `ffmpeg`.
- The machine has Command Line Tools only (no Xcode), so the app must build with `swift build` and be packaged by `scripts/bundle.sh`:
  - Builds release binary.
  - Creates `build/Quilt.app/Contents/{MacOS,Resources}`.
  - Writes `Info.plist` (bundle id `dev.quilt.Quilt`, name Quilt, executable Quilt, minimum system 14.0, high resolution capable, document types for movie files).
  - Ad-hoc signs the bundle (`codesign --force --sign -`).
- App is not sandboxed and requests no entitlements beyond user-selected file access.

### 8.2 Structure

```
Package.swift
Sources/Quilt/
  QuiltApp.swift            App entry point, window, commands
  Models/                   Clip, ClipStatus, ResolutionOption
  Services/
    MediaInspector.swift    AVFoundation probe and validation
    ResolutionPlanner.swift Pure candidate calculation
    CompositionBuilder.swift Composition + video composition assembly
    ExportService.swift     Export, progress, cancellation, atomic move
  Views/                    ClipListView, ClipRow, ResolutionPicker, ExportPanel
Tests/QuiltTests/           ResolutionPlanner, inspector, and export integration tests
scripts/bundle.sh
```

### 8.3 Pipeline

1. **Inspect** each file with `AVURLAsset` async loading: tracks, duration, natural size, preferred transform, nominal frame rate, audio tracks, format descriptions. Derive display size and HDR status. Produce a `Clip` value with metadata.
2. **Plan** candidates with the pure, synchronous `ResolutionPlanner`.
3. **Build** an `AVMutableComposition`:
   - One video composition track; insert each clip's first video track segment sequentially. Keep each source's preferred transform as a per-clip instruction.
   - One audio composition track; insert each clip's first audio track segment limited to its video duration, leaving empty ranges where audio is absent.
   - Build an `AVMutableVideoComposition` with `renderSize` equal to the selected resolution, `frameDuration = 1 / outputFPS`, and one instruction per clip whose transform and layer instructions fit the upright source inside the canvas with black background.
4. **Export** with `AVAssetExportSession` (preset `highestQuality`, file type `.mp4`, `shouldOptimizeForNetworkUse = true`) to the hidden temporary file, reporting progress and supporting cancellation. If this cannot guarantee the output requirements (exact dimensions, H.264, frame rate), replace the export step with an `AVAssetWriter` pipeline without changing this specification's external behavior.
5. **Finalize**: atomically replace the destination on success; delete the temporary file on failure or cancellation.

Composition and export work runs off the main actor. UI state is owned by a `@MainActor` observable model; export progress updates are delivered to the main actor.

### 8.4 Architecture rules

- `ResolutionPlanner` and display-size computation are pure functions over plain values, independent of AVFoundation types, and are covered by unit tests.
- File inspection and export are the only AVFoundation-heavy services; views do not call AVFoundation directly.
- Multiple clips are never merged by reading whole files into memory; the pipeline streams via AVFoundation.

## 9. Tests

### 9.1 Unit tests

- Resolution candidates for all § 6 examples, duplicates, odd dimensions, rotation, single clip, tie-breaking.
- Label mapping for known and unknown resolutions.

### 9.2 Integration tests

- Generate synthetic clips with AVAssetWriter (solid colors, distinct durations, with and without audio, different resolutions and orientations).
- Probe each synthetic clip and assert metadata.
- Export a two- and three-clip stitch at max canvas and at a lower candidate; reopen the output and assert: dimensions, duration within one frame, video and audio tracks present, orientation, no audio for silent sources.
- HDR fixture (or format-description unit test) is rejected.

### 9.3 Manual acceptance checklist

- Adding via picker and drag and drop, reordering, removing, clearing.
- Resolution list updates correctly as clips change; selection fallback works.
- Export progress, cancel with cleanup, failure cleanup, replace-existing flow.
- Completion actions Reveal in Finder and Play work.
- Output plays in QuickTime, has correct order, orientation, bars, audio sync, and resolution.
- App remains responsive during a long export (e.g. five 4K clips).

## 10. Acceptance criteria

v1 is accepted when:

1. A user can add two or more videos, reorder them, pick a resolution from source-derived candidates, and export an MP4.
2. The selected resolution is used exactly, and no candidate exceeds the max canvas.
3. Output plays start to finish in QuickTime with clips in order, hard cuts, correct upright orientation, fitted video with black bars where needed, and continuous audio matching each clip's video.
4. All error, cancellation, and cleanup behaviors in § 4.4 and § 7 hold.
5. `swift test` passes, and `./scripts/bundle.sh` produces a launchable app on a machine with Command Line Tools only.

## 11. Milestones

1. Package scaffold, resolution planner, display-size math, unit tests.
2. Media inspection and synthetic-clip test fixtures.
3. Composition builder and export service with integration tests.
4. SwiftUI clip list, resolution picker, export flow, completion/error states.
5. App bundling script, manual acceptance pass, polish.
