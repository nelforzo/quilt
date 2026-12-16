# Quilt

A quick native macOS utility: drop a bundle of videos, get one stitched video in chronological order. Multiple drops queue up; one export runs at a time.

- **Specs:** [SPEC.md](SPEC.md)
- **Status:** In development — core utilities and media inspection complete; export pipeline, queue, and UI pending.
- **Platform:** macOS 14+, Apple Silicon, Swift and AVFoundation. No third-party dependencies.

## Build (planned)

```sh
swift test
./scripts/bundle.sh      # produces build/Quilt.app
open build/Quilt.app
```
