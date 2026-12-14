# Phasma release notes

## 1.0.0 · Build 2 · Release candidate · December 13, 2026

Phasma is a native motion graphics and compositing app for Apple silicon Macs running macOS 26 or later.

### Added

- Preview text animations on a selected layer, animate shapes and masks, refine motion
  in the graph editor and combine shots with cameras, tracking, mattes and effects.
- Render movies, transparent overlays and image sequences while you continue editing.
- Apply a 1D shaper and a 3D color cube together from a single embedded LUT.

### Changed

- Phasma now uses [PrismColor](docs/color.md) for color conversion, grading, keying
  and delivery. The project format, effect IDs and keyframes are unchanged. Keep a copy
  of older projects and compare frames before delivery, especially HDR sources, color
  wheels, white balance, keys, curves and LUTs.
- Opening a project now reports invalid edits or non-file media references before
  replacing the current document.

### Fixed

- Recovering a saved project resolves original media and proxies from the project folder.
- Autosave waits for edits and stops scheduling writes after a successful snapshot.
- Modified arrow and Page Up shortcuts reach the rest of the app when the timeline has focus.

### Known limitations

- Movie output and monitoring are Rec. 709 SDR, including 10-bit HEVC. This build has
  no HDR mastering mode. On demanding UHD titles with motion blur, use Half for preview.
- An opaque motion-blurred composite can lose one level of 8-bit alpha. Inspect the
  exported overlay over a contrasting background when exact coverage matters.
- The expression language is a subset. There is no AEP import, third-party plug-in
  support, 3D lighting or depth of field. SVG and Lottie exchange cover a subset of each format.
- The packaged app is signed ad hoc. macOS may block a downloaded copy.
