# Quilt App Icon — Image Generation Prompt

## Output target

Generate one **1024 × 1024 px square PNG** (1:1 aspect ratio), sRGB, opaque, with no baked rounded corners, border, outer drop shadow, or transparency. Save the result in this repo as:

```
design/AppIcon-source.png
```

The background must fill the entire square edge to edge. The macOS rounded-square mask, padding, and `.icns` conversion will be applied afterward.

## Main prompt

> A modern macOS app icon for a video stitching utility called Quilt. Square 1024x1024, 1:1. Design the image for a centered rounded-square macOS mask: all primary shapes — the four bold simplified video-frame panels in a 2x2 patchwork quilt, their subtle stitched seams, and the crisp white rounded play triangle centered over them — must stay comfortably inside the central safe area (roughly the middle 65% of the canvas), with generous margin on all sides. Do not let any panel, corner, or shape approach or touch the edges or corners of the canvas. The deep charcoal-to-indigo gradient background must bleed seamlessly all the way to all four edges and continue smoothly into every corner, with no visible square boundary, no inset tile, no outer frame, and no container shape, so that when the icon is cut to a rounded square only uninterrupted background is trimmed and the rounded corners never overlap or clip the artwork. Each panel is a rounded rectangle with a simple abstract video still in a distinct rich color: coral red, golden amber, teal, and soft cream-blue. Style: polished modern macOS app icon, clean vector-like geometry with subtle soft depth and gentle inner highlights, high contrast, friendly and professional. Large simple shapes, strong silhouette, minimal detail, highly legible at small sizes (16–32 px). No film cameras, no clapperboards, no photorealism, no clutter, no text or letters.

## Negative prompt (if supported)

> text, letters, typography, logo, watermark, numbers, clapperboard, camera, film reel, photorealism, clutter, busy details, thin lines, noisy texture, low contrast, pastel haze, square tile, inset rounded-square tile, visible square background boundary, panels touching canvas edges, shapes near corners, cut-off shapes, cropped corners, framed square, bevelled square container, rounded-square mask, baked macOS icon frame, transparent corners, outer drop shadow, border, 3D mockup, multiple icons, collage, UI window, screenshots.

## Handoff notes

- The final macOS mask keeps the centered 824 × 824 px rounded square (100 px trimmed from every side, ~185 px corner radius). Keep the motif well inside that region and let only the full-bleed background extend to the 1024 × 1024 canvas edges.
- Do not add a second container, backing tile, frame, or rounded-square panel around the motif; those shapes get clipped by the macOS mask.
- Avoid very thin stitch or filmstrip details that disappear below 32 px; the four panels and play triangle should carry the silhouette.
- Once `design/AppIcon-source.png` is present, it can be converted into an `AppIcon.icns` iconset and wired into `scripts/bundle.sh` / `Info.plist`.
