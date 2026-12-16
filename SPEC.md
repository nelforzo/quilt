# Quilt — Specification

Version: 0.3
Status: Implemented

## 1. Purpose

Quilt is a quick, native macOS utility that joins one or more dropped videos into a single output video. Multiple files in one drop are sorted chronologically and stitched automatically; a single dropped file is re-encoded on its own (for example, downscaled to 1080p, 720p, or 480p to make it smaller). Each drop creates one job; jobs run one at a time in a FIFO queue. The user can pick the maximum resolution or a lower target (1080p, 720p, 480p). Output goes next to the source video with a short, date-based, unique filename.

The design favors a fast workflow (drop and forget), good output quality at small file sizes (HEVC), and simple, predictable behavior.

## 2. Scope

### 2.1 In scope (v1)

- Drag and drop of video files onto the window; every drop is one job.
- All valid videos in a drop are joined into one output video, in chronological order; a single valid video is re-encoded (for example, downscaled to reduce file size).
- Output resolution setting: **Max** (default), **1080p**, **720p**, **480p**; never upscales above the largest source.
- Queue of jobs with one active export; new drops are queued behind existing work.
- Cancel queued or currently processing jobs, with confirmation.
- Automatic output naming and location, with no save panel.
- HEVC video + AAC audio in MP4, targeting good quality at a modest file size.
- Progress, completion actions, failure reporting, cleanup of partial files.

### 2.2 Out of scope (v1)

- Manual ordering, trimming, splitting, transitions, filters, crop-to-fill, speed changes.
- Titles, overlays, subtitles, background music, audio mixing, normalization, or crossfades.
- HDR output; HDR sources are rejected (see § 5.3).
- Standard-resolution presets beyond the four choices in § 4.3.
- Folder drops, recursive scanning, file pickers, or non-drag-and-drop ingestion.
- Queue reordering, pausing, resuming, retrying, or persistence across launches.
- A job combining files from more than one drop.
- Batch parallelism (more than one export at a time).
- App Store sandboxing, notarization, Intel builds, automatic updates.

## 3. Terminology

- **Drop:** One drag-and-drop operation that delivers one or more files to the window. Each drop creates exactly one job.
- **Job:** One queued request to stitch all valid videos from one drop into one output file. A job holds its input file URLs, the resolution setting captured at drop time, a state, and progress.
- **Clip:** A dropped file that has a readable, non-empty SDR video track and is therefore included in a job.
- **Display size:** A clip's width × height after applying rotation metadata, with each dimension rounded down to an even integer (minimum 2).
- **Max canvas:** The display size with the largest pixel area among a job's clips. Ties: larger width, then earlier chronological position. The max canvas defines the output orientation and aspect ratio.
- **Output canvas:** The exact width × height of a job's output, derived from the max canvas and the job's resolution setting (§ 6).
- **Fit:** Scale uniformly to the largest size that fits inside the output canvas, center it, and fill the remaining area with black. Never crop or stretch.

## 4. User experience

### 4.1 Window

- Single window titled **Quilt**, minimum content size 560 × 420 pt.
- Top bar: **Resolution** picker and a short drop hint. The picker is always enabled; changing it affects jobs created by later drops only.
- Main area: the job queue. When empty, it shows a large drop target: "Drop videos here" with subtext "Drop one or more videos. Each drop becomes one video, sorted oldest first and stitched together."
- Dropping files anywhere on the window is accepted, including while another job is processing.
- Closing the window quits the app (utility behavior).

### 4.2 Drops and jobs

- Valid dropped items are regular files. Folders, symlinks to folders, and non-file items are ignored.
- If no regular files remain after filtering, the drop creates no job.
- Duplicate file URLs within the same drop are included once (first occurrence kept).
- A drop immediately appends one job in **Waiting** state, at the end of the queue. Nothing blocks the drop.
- A job needs at least one clip; this is validated when the job starts (§ 5.1). A drop with no valid clips ends as **Failed** with a clear reason and creates no output. A single valid clip is re-encoded using the selected resolution setting.
- Files are never modified, moved, or deleted. Only the new output file is written.
- The resolution setting at the moment of the drop is stored in the job and does not change afterwards.

### 4.3 Resolution picker

- Options, in order: **Max** (default), **1080p**, **720p**, **480p**. The minimum selectable target is 480p.
- **Max** uses the job's max canvas as the output canvas.
- A numeric option requests that the output's shorter side be that many pixels, preserving the max canvas aspect ratio and never upscaling (§ 6).
- The picker does not depend on the drops, so it can be set once and forgotten. The actual output resolution of each job is determined when that job starts and is shown on the job row.

### 4.4 Queue

- Jobs run strictly FIFO, one at a time. A job transitions: **Waiting** → **Processing (Inspecting → Encoding)** → **Completed** or **Failed**. Canceled jobs are removed.
- Each row shows, depending on state:
  - Waiting: input count, resolution setting, and "Waiting".
  - Processing: "Inspecting…" or a progress bar with percentage and "Clip X of Y"; the output filename and resolution once known.
  - Completed: output filename, resolution, duration, file size, and **Reveal in Finder** and **Play** actions.
  - Failed: a one-line reason and a **Dismiss** action.
- Skipped invalid files are summarized on the completed row or in the failure reason (e.g. "1 file skipped — unsupported format").
- Completed and failed rows stay until dismissed, removed by **Clear Finished**, or the app quits. They are not persisted.
- **Clear Finished** removes all completed and failed rows; it never affects waiting or processing jobs.

### 4.5 Cancellation

- Every waiting or processing row has a **Cancel** action. It always presents a confirmation alert:
  - Waiting job: "Remove this queued job? Its videos will not be stitched." Confirm button **Cancel Job**; secondary **Keep**.
  - Processing job: "Cancel the current export? The partial output will be deleted." Confirm button **Cancel Export**; secondary **Keep**.
- Canceling a waiting job removes it from the queue without touching any files.
- Canceling a processing job stops encoding, deletes the partial temporary file, removes the job from the queue, and then starts the next waiting job. Canceling is not an error and shows no failure row.
- Dismissing completed or failed rows needs no confirmation.

### 4.6 Quitting

- If there are waiting or processing jobs, quitting asks "Quit and cancel the remaining jobs?" and warns that the partial output will be deleted. Confirming cancels the active export, deletes its partial file, removes the queue, and quits. Canceling the dialog keeps the app open and leaves the active export running.
- With no unfinished jobs, quitting happens immediately; completed/failed rows are discarded.

### 4.7 Output location and filename

- Output directory: the directory of the chronologically earliest clip in the job. When all inputs are in one folder, the output lands next to them.
- Filename: `YYYY-MM-DD-xxxx.mp4`, where:
  - `YYYY-MM-DD` is the local calendar date of the earliest clip's chronological timestamp (§ 5.2).
  - `xxxx` is a random 4-character lowercase base-36 identifier (`0-9`, `a-z`).
- Example: `2026-03-14-k7q2.mp4` (19 characters including extension).
- Quilt never overwrites an existing file. If the name already exists, a new identifier is generated until the name is free.
- Output is written to a hidden temporary file in the destination directory, then atomically moved to the final name on success. A partial file is never left at the final path.

## 5. Functional requirements

### 5.1 Input validation

- Accepted containers: `.mov`, `.mp4`, `.m4v`, `.mpg`, `.mpeg`, `.avi`, `.mkv` — accepted only if AVFoundation can read the file and it has at least one video track with positive duration.
- A file is a valid clip when it has a readable video track with positive duration and is not HDR (§ 5.3).
- The first video track is used; other video tracks are ignored.
- If a readable audio track exists, the first one is used; otherwise the clip contributes silence.
- Invalid files in a drop (unreadable, unsupported codec/container, no video track, zero duration, HDR, folder) are skipped and listed by filename and reason in the job summary. They do not fail the job by themselves.
- If no valid clips remain, the job fails with "No valid videos were found" and the skip details. No output is created. One valid clip is sufficient to create a job output.
- Validation and inspection happen when the job reaches the front of the queue, not at drop time.

### 5.2 Chronological ordering

Clips in a job are sorted oldest first by a single effective timestamp per clip, determined as follows:

1. Embedded creation date exposed by AVFoundation (common metadata creation date, which includes QuickTime creation dates), if present and valid.
2. Otherwise, the file's filesystem creation date.
3. Otherwise, the file's content modification date.
4. If none is available, the file is treated as having timestamp 0 (before all dated files).

Tie-breakers within the same job:

1. Effective timestamp ascending.
2. Filename ascending using localized standard comparison (case-insensitive, numeric-aware).
3. Full standardized path ascending.

The timestamp used for sorting is the clip's chronological timestamp; the earliest clip supplies both the output directory and the filename date. Embedded timestamps are absolute; the filename date is rendered in the user's local time zone.

### 5.3 Clip timing and color

- A clip's duration is the duration of its first video track; any leading offset is trimmed so each clip starts at zero.
- Audio is taken from the same interval of the source timeline and then padded with silence or trimmed to match the video duration. A/V sync must not drift.
- Clip durations are preserved at source precision; total output duration equals the sum of clip durations within one output frame.
- Output is 8-bit SDR, Rec.709.
- SDR sources (8-bit or 10-bit) are accepted and converted to the output format.
- HDR sources (PQ or HLG transfer characteristics) are skipped with reason "HDR video is not supported".
- Source rotation metadata is applied so output frames are upright with no rotation metadata.

### 5.4 Output video format and quality

- Container: MP4, playable in QuickTime Player and Safari on macOS 14+.
- Video codec: **HEVC (H.265)**, Main profile, 8-bit 4:2:0, SDR Rec.709. HEVC is chosen over H.264 for materially smaller files at comparable quality.
- Encoding strategy: single-pass, quality-oriented variable bitrate aimed at roughly **0.07 bits per pixel per frame**: target bitrate ≈ `0.07 × width × height × fps`, clamped to **800 kbps – 25 Mbps**. The bitrate is guidance, not a hard ceiling; quality must not be sacrificed below a visually clean result for typical content. No multi-pass encoding.
- The HEVC hardware encoder is used when available, with a software fallback. Encoding speed is secondary to quality and file size, but the pipeline must not add avoidable delay or use inefficient intermediate codecs.
- Resolution: exactly the job's output canvas.
- Frame rate: highest nominal frame rate among the job's clips, capped at 60 fps. Fractional rates (29.97, 59.94) are preserved. A clip reporting no usable rate is assumed to be 30 fps. All clips are conformed to this single rate; frames are duplicated or dropped as needed.
- Each clip is fitted into the output canvas over a black background.
- Clips appear in chronological order, each exactly once, with hard cuts, contiguous timestamps, no gaps or overlaps, and a monotonic timeline starting at zero.
- Output frames are upright and have the exact output canvas dimensions.

### 5.5 Output audio

- AAC-LC, 48 kHz, stereo, 128 kbps.
- Mono sources play on both channels; sources with more than two channels are downmixed to stereo.
- Clips without audio produce silence for their full duration.
- Original levels are preserved. No normalization, crossfades, or mixing.
- The output has one continuous audio track spanning the full video duration.

### 5.6 Finalization

- `moov` is placed at the start of the file (network-optimized MP4) when the writer supports it.
- No source metadata beyond what the encoder writes is copied into the output.
- The output is moved to its final name only after the encode completes and the file is readable and non-empty. Existing files are never replaced.
- On failure or cancellation, the temporary file is deleted and the destination directory contains no new partial files.

## 6. Resolution rules

### 6.1 Max canvas

For a job's valid clips:

1. Compute each clip's display size.
2. **Max canvas** = display size with the largest area; tie → larger width; tie → earliest chronological clip.
3. The max canvas's orientation and aspect ratio define the output. There is no uncapped selection beyond it.

### 6.2 Applying the resolution setting

Let `short = min(maxW, maxH)`.

- Setting **Max**: output canvas = max canvas.
- Setting **T** in {480, 720, 1080}:
  - If `T ≥ short`: output canvas = max canvas (never upscale).
  - Otherwise scale = `T / short`; output width and height are `maxW × scale` and `maxH × scale`, each rounded to the nearest even integer (ties away from zero), minimum 2.
- Output dimensions are always even. The output's shorter side is approximately `min(T, short)`; downscaling never takes the shorter side below 480p unless the source max itself is already lower.

The picker offers only Max, 1080p, 720p, and 480p. No arbitrary or source-derived intermediate resolutions are added.

### 6.3 Examples

| Max canvas | Setting | Output canvas |
|---|---|---|
| 3840×2160 | Max | 3840×2160 |
| 3840×2160 | 1080p | 1920×1080 |
| 3840×2160 | 720p | 1280×720 |
| 3840×2160 | 480p | 854×480 |
| 1440×1080 | Max or 1080p | 1440×1080 |
| 1440×1080 | 720p | 960×720 |
| 1440×1080 | 480p | 640×480 |
| 1080×1920 | 720p | 720×1280 |
| 1080×1920 | 480p | 480×854 |
| 2560×1080 | 720p | 1706×720 |
| 640×360 | Max, 1080p, 720p, or 480p | 640×360 |

## 7. Edge cases and errors

| Condition | Behavior |
|---|---|
| Drop contains no valid clips | Job fails with "No valid videos were found" and skip details; no output |
| Drop contains some invalid files and at least one valid clip | Invalid files skipped and reported; job completes with the valid clips (re-encoding a single clip when only one is valid) |
| Duplicate URL within one drop | Included once |
| Folder, alias to a folder, or non-file item dropped | Ignored |
| HDR source | Skipped with "HDR video is not supported" |
| Source file moved or deleted before its job starts | Treated as invalid; skip; job fails if no valid clips remain |
| Source file becomes unreadable during export | Export fails; partial file deleted; job marked Failed |
| Encoder failure or unsupported configuration | Export fails; partial file deleted; job marked Failed |
| Insufficient disk space | Export fails; partial file deleted; job marked Failed |
| Output directory not writable | Job fails before encoding starts |
| Output name collision | Identifier regenerated until free; existing files untouched |
| Cancel waiting job | Confirmation, then removed; no files touched |
| Cancel processing job | Confirmation, then export stops, partial file deleted, job removed, next job starts |
| Cancel confirmation declined | Job continues unchanged (encoding is not paused) |
| Quit with waiting or processing jobs | Confirmation; confirm cancels all unfinished jobs, deletes partial, quits |
| Quit with no unfinished jobs | Quits immediately |
| Clip has no audio | Its segment is silent |
| Clip has rotation metadata | Display size and output are upright |
| Clip dimensions are odd | Display size rounded down to even |
| All clips in a job are from different folders | Output goes to the earliest clip's folder |

## 8. Technical design

### 8.1 Platform and build

- Swift 6 toolchain, SwiftPM executable product `Quilt`, macOS deployment target 14.0, Apple Silicon (`arm64`).
- Frameworks: SwiftUI, AppKit, AVFoundation, CoreMedia, CoreVideo, CoreGraphics, AudioToolbox, VideoToolbox, UniformTypeIdentifiers. No third-party packages and no bundled `ffmpeg`.
- The machine has Command Line Tools only (no Xcode), so the app must build with `swift build` and be packaged by `scripts/bundle.sh`:
  - Builds the release binary.
  - Creates `build/Quilt.app/Contents/{MacOS,Resources}`.
  - Writes `Info.plist` (bundle id `dev.quilt.Quilt`, name Quilt, executable Quilt, minimum system 14.0, high resolution capable, document types for movie files).
  - Ad-hoc signs the bundle (`codesign --force --sign -`).
- Not sandboxed; no entitlements beyond user-selected file access.

### 8.2 Structure

```
Package.swift
Sources/
  QuiltCore/                Library; pure logic, no SwiftUI or AVFoundation
    Chronology.swift        Timestamp selection and deterministic sort
    ResolutionPlanner.swift Max canvas, display sizes, output canvas
    OutputNamer.swift       Date formatting and collision-free naming
  QuiltMedia/               Library; AVFoundation media services and queue engine
    Clip.swift              Clip metadata, skip reasons, inspection result
    MediaInspector.swift    Probe, validation, HDR detection, skip reasons
    StitchPlan.swift        Resolved plan, errors, export result
    CompositionBuilder.swift Plan resolution, video composition, fit transforms
    ExportService.swift     HEVC/AAC encoding, audio assembly, progress, finalization
    Job.swift               Job phases, completion/failure, confirmation prompts
    JobQueue.swift          Observable FIFO queue, worker, cancellation, quit cleanup
  Quilt/                    App executable
    QuiltApp.swift          App entry point, AppDelegate quit handling, window scene
    ContentView.swift       Top bar, queue list, drop destination, confirmation alert
    Views/                  DropZone, DropHighlight, ResolutionPicker, JobRow, Formatting
Tests/QuiltCoreTests/       Swift Testing suites for the pure units
Tests/QuiltMediaTests/      Fixtures plus inspector, composition, export, and queue tests
design/AppIcon.icns         App icon bundle resource (ad-hoc bundle)
design/AppIcon.png          Optimized 1024px masked icon source
design/app-icon-prompt.md   Image generation prompt for the icon
scripts/bundle.sh
```

### 8.3 Pipeline

1. **Enqueue:** the drop handler collects file URLs, deduplicates within the drop, captures the resolution setting, creates a Waiting job, and appends it to the main-actor queue.
2. **Inspect (at the head of the queue):**
   - Probe each URL with `AVURLAsset` async loading: tracks, duration, natural size, preferred transform, nominal frame rate, audio tracks, format descriptions (HDR detection).
   - Build clips with effective timestamps and reasons for skipped files.
   - Fail early if no valid clips remain.
3. **Plan:** sort clips chronologically; compute display sizes, max canvas, output canvas, and output frame rate with pure functions.
4. **Geometry:** for each clip, compute the upright-and-fit transform from its natural size, preferred transform, and the output canvas. Convert the transform from AVFoundation's top-left coordinates to CoreImage's bottom-left coordinates. AV video composition is not used because its built-in compositor preserves source frame timing, which produces wrong duration and cadence for mixed frame-rate clips.
5. **Encode:** write the output with `AVAssetWriter`:
   - Each clip's first video track is read sequentially with `AVAssetReaderTrackOutput` as BGRA frames. Output frames are generated on the exact output cadence from zero, selecting the latest source frame at or before each frame's source time (holding/duplicating frames as needed for lower-rate sources). Each frame is transformed, fitted over a black canvas, and rendered with CoreImage into the output pixel buffer. This keeps mixed-frame-rate clips at real-time duration and the total duration within one output frame.
   - Video input: HEVC Main 8-bit, target bitrate per § 5.4, pixel buffers matching the output canvas, Rec.709 color properties.
   - Audio is read per clip with `AVAssetReaderTrackOutput` as 48 kHz stereo LPCM; leading/trailing gaps and silent clips are filled with generated silence, and audio is trimmed/padded to clip duration before AAC-LC encoding at 128 kbps.
   - Video and audio inputs are appended concurrently (one task each) so AVAssetWriter's interleaving backpressure cannot stall long exports.
   - Progress advances with the encoded video timeline and reaches 100% after audio and finalization.
   - Cancellation is checked while reading/rendering frames and audio and while waiting for writer readiness; it stops the reader/writer and deletes temporary artifacts promptly.
6. **Finalize:** confirm the writer finished successfully, pick a free final name (regenerate the identifier on collision), atomically move the temporary file into place without overwriting, remove any AVAssetWriter network-optimization sidecar files, and report output size/duration. On any failure or cancellation, delete the temporary file and sidecars.

All inspection, composition, and encoding work runs off the main actor. UI state is owned by a `@MainActor` observable model. A single worker consumes jobs FIFO; canceling the active job cancels its worker task and waits for cleanup before starting the next job.

### 8.4 Architecture rules

- `Chronology`, `ResolutionPlanner`, and `OutputNamer` (date formatting aside) are pure functions over plain values, independent of AVFoundation types, and are covered by unit tests.
- `QuiltMedia` owns all AVFoundation inspection and encoding services; `QuiltCore` stays free of AVFoundation.
- Views never call AVFoundation directly; they observe the queue model.
- Clips are streamed, never loaded wholly into memory.
- Temporary files are named `.quilt-<uuid>.partial.mp4` in the output directory and exist only during an active job.

## 9. Tests

### 9.1 Unit tests

- Chronological sort: embedded date, file creation fallback, modification fallback, missing date; filename/path tie-breakers; determinism.
- Display size: rotation, odd dimensions, minimum even size.
- Max canvas: area, width tie, chronological tie-break; portrait and ultrawide.
- Resolution settings: all § 6.3 examples, no upscaling, even rounding, target caps.
- Output naming: date format, 4-character base-36 suffix, collision regeneration, never overwrite.
- Drop handling: dedupe within drop, folder/non-file filtering, resolution captured per job.
- Queue: FIFO order, single active job, cancel waiting vs processing transitions, clear finished.

### 9.2 Integration tests

- Generate synthetic clips with AVAssetWriter (distinct solid colors, durations, resolutions, orientations, with/without audio, embedded creation dates).
- Inspect and sort a mixed bundle; assert order and skip reasons.
- Export a multi-clip job at Max, 1080p, 720p, and 480p; reopen the output and assert HEVC codec, dimensions, duration within one frame, frame rate, audio format, presence of silence, and no rotation metadata.
- Export a single clip at a lower resolution (e.g. 1280×720 → 854×480) and assert the output is re-encoded with the expected dimensions, codecs, duration, audio, and frame content.
- Export mixed-frame-rate clips (e.g. 30 fps + 24 fps) and assert video duration/cadence stay real-time; export asymmetric rotated content and compare sampled colors against AVFoundation's preferred-transform display image.
- Verify output location and filename pattern; verify existing file is never overwritten and a collision produces a different suffix.
- Verify cancellation and failure delete the partial file and leave no final output.
- HDR fixture (or format-description unit test) is skipped with the expected reason.

### 9.3 Manual acceptance checklist

- Drop one bundle; verify automatic chronological stitch and output next to the earliest clip.
- Drop a single video at a lower resolution setting; verify it is re-encoded smaller next to the source.
- Make multiple drops, including while an export runs; verify FIFO processing and UI responsiveness.
- Change the resolution picker between drops; verify each job uses the setting captured at its drop.
- Cancel a waiting job and a processing job; verify confirmations, cleanup, and the next job starting automatically.
- Quit with unfinished jobs; verify the prompt and cleanup.
- Play outputs in QuickTime and Safari; verify order, orientation, black bars, audio sync, and approximate expected file size.
- Drop invalid files, HDR clips, folders, and duplicates; verify reported reasons and behavior.
- Drop inputs from multiple folders; verify output location is the earliest clip's folder.

## 10. Acceptance criteria

v1 is accepted when:

1. Dropping one or more valid videos automatically produces one HEVC/AAC MP4: multiple videos are stitched in chronological order, and a single video is re-encoded using the selected resolution setting.
2. Each drop becomes one queued job; jobs process FIFO with only one active export; drops during processing are queued.
3. Resolution options are Max (default), 1080p, 720p, and 480p; output uses the computed canvas exactly and never upscales.
4. Output is saved beside the earliest clip, named `YYYY-MM-DD-xxxx.mp4`, never overwriting and never leaving partial files.
5. Cancellation works for waiting and processing jobs with confirmation, deletes partial output, and advances the queue.
6. Output plays start to finish with clips in order, upright frames, fitted video with black bars, correct duration, and continuous synced audio.
7. `swift test` passes and `./scripts/bundle.sh` produces a launchable app on a machine with Command Line Tools only.

## 11. Milestones

1. Package scaffold; pure units: chronology, resolution planner, output namer, with tests.
2. Media inspection, validation, skip reasons, synthetic clip fixtures.
3. Composition builder and HEVC/AAC export pipeline with integration tests.
4. Queue model and cancellation/quit handling with tests.
5. SwiftUI drop zone, picker, queue rows, progress, actions, confirmations.
6. Bundling script, manual acceptance pass, polish.
