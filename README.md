# Quilt

A quick native macOS utility: drop a bundle of videos, get one stitched video in chronological order. Multiple drops queue up; one export runs at a time.

- **Specs:** [SPEC.md](SPEC.md)
- **Status:** Specifications defined; implementation not started.
- **Platform:** macOS 14+, Apple Silicon, Swift and AVFoundation. No third-party dependencies.

## Build (planned)

```sh
swift test
./scripts/bundle.sh      # produces build/Quilt.app
open build/Quilt.app
```
