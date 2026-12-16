# Quilt

A quick native macOS utility: drop one or more videos and get one output video. Multiple clips are stitched in chronological order; a single clip is re-encoded (for example, downscaled to reduce size). Multiple drops queue up; one export runs at a time.

- **Specs:** [SPEC.md](SPEC.md)
- **Status:** v1 complete — core pipeline, queue, SwiftUI interface, and app bundle script.
- **Platform:** macOS 14+, Apple Silicon, Swift and AVFoundation. No third-party dependencies.

## Build

```sh
swift test
./scripts/bundle.sh      # builds build/Quilt.app (release, ad-hoc signed)
open build/Quilt.app
```
