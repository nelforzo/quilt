# Quilt App Icon — Image Generation Prompt

## Output target

Generate one **1024 × 1024 px square PNG** (1:1 aspect ratio), sRGB, opaque, with no baked rounded corners, border, outer drop shadow, or transparency. Save the result in this repo as:

```
design/AppIcon-source.png
```

The artwork should fill the entire square edge to edge. The macOS icon shape, padding, and `.icns` conversion will be applied afterward.

## Main prompt

> A modern macOS app icon for a video stitching utility called Quilt. Square 1024x1024, 1:1. Full-bleed artwork filling the whole canvas edge to edge, with no rounded corners, no border, no outer shadow, and no text or letters. Central motif: four bold, simplified video-frame panels arranged in a clean 2x2 patchwork quilt, joined by subtle stitched seams. Each panel is a rounded rectangle with a simple abstract video still in a distinct rich color: coral red, golden amber, teal, and soft cream-blue. A crisp white rounded play triangle sits centered over the joined panels as the clear focal point. Deep charcoal-to-indigo gradient background visible around the panels. Style: polished modern macOS app icon, clean vector-like geometry with subtle soft depth and gentle inner highlights, high contrast, friendly and professional. Large simple shapes, strong silhouette, minimal detail, highly legible at small sizes (16–32 px). No film cameras, no clapperboards, no photorealism, no clutter.

## Negative prompt (if supported)

> text, letters, typography, logo, watermark, numbers, clapperboard, camera, film reel, photorealism, clutter, busy details, thin lines, noisy texture, low contrast, pastel haze, rounded-square mask, baked macOS icon frame, transparent corners, outer drop shadow, border, 3D mockup, multiple icons, collage, UI window, screenshots.

## Handoff notes

- Keep the central motif inside roughly the middle 70% of the canvas so it survives macOS icon padding.
- Avoid very thin stitch or filmstrip details that disappear below 32 px; the four panels and play triangle should carry the silhouette.
- Once `design/AppIcon-source.png` is present, it can be converted into an `AppIcon.icns` iconset and wired into `scripts/bundle.sh` / `Info.plist`.
