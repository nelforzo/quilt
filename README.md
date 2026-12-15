# Quilt

A native macOS app that stitches videos together, in order, into one longer video.

- **Specs:** [SPEC.md](SPEC.md)
- **Status:** Specifications defined; implementation not started.
- **Platform:** macOS 14+, Apple Silicon, built with Swift and AVFoundation. No third-party dependencies.

## Build (planned)

```sh
swift test
./scripts/bundle.sh      # produces build/Quilt.app
open build/Quilt.app
```
