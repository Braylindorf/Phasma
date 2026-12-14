# Phasma

Animate a title, key a foreground or composite a shot on an Apple silicon Mac. Phasma
combines a layer timeline, a graph editor and a Metal viewer. Preview text animations
on your own words, adjust the timing, then queue a movie or an image sequence.

**[Download Phasma 1.0.0](https://github.com/Braylindorf/Phasma/releases/tag/v1.0.0) · macOS 26 or later · Apple silicon · [Apache 2.0](LICENSE)**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workspace-dark.png">
  <img alt="Phasma’s Main Title composition in the viewer with its layers and animation timeline" src="docs/images/workspace-light.png">
</picture>

## Install a packaged build

Download [Phasma-1.0.0-arm64.zip](https://github.com/Braylindorf/Phasma/releases/download/v1.0.0/Phasma-1.0.0-arm64.zip)
and its [SHA-256 checksum](https://github.com/Braylindorf/Phasma/releases/download/v1.0.0/Phasma-1.0.0-arm64.zip.sha256)
into the same folder. Run these commands there to verify the archive and the extracted
app before dragging Phasma to Applications.

```sh
shasum -a 256 -c Phasma-1.0.0-arm64.zip.sha256
ditto -x -k Phasma-1.0.0-arm64.zip Phasma-1.0.0
codesign --verify --deep --strict Phasma-1.0.0/Phasma.app
```

The app is signed ad hoc and has no Apple notarization. macOS may block a downloaded
copy. The signature checks integrity and carries no verified publisher identity.
Read the [release notes](CHANGELOG.md) before opening a project from a development build.

## Build from source

Install Xcode 26 or later with Swift 6.2 or later and complete first-launch setup.
In the directory containing `Package.swift`, run

```sh
scripts/bundle.sh release
open build/Phasma.app
```

Swift Package Manager resolves [PrismColor 1.0.0](https://github.com/Braylindorf/PrismColor/tree/v1.0.0)
from the public package on the first build. Everything else uses Apple frameworks.
No signing account or sibling checkout is required.

## Make a title

1. Press ⌘N to create a composition. Drag footage into the Project panel and add it to
   the timeline. Use the Text tool to type a title in the viewer.
2. Select the text layer and open Text Animations in Effects & Presets. Preview a style
   and apply it. Adjust timing in Effect Controls or use the graph editor for custom easing.
3. Press Space to preview. Set the work area with B and N, then press ⌘M to add the
   composition to the render queue. Choose ProRes 4444 with alpha for an overlay or
   H.264 for a finished movie.

## Work with layers

- Combine footage, text, shapes, solids, adjustment layers and nested compositions.
  Track a region to a null, parent a layer to it, or place layers in 3D with a camera.
- Animate properties with keyframes, Bézier paths, a JavaScript-style expression subset
  or presets. Shape the composite with masks, track mattes, blend modes and motion blur.
- Interpret media, edit with proxies and relink files. A `.phasma` project is a package
  that references source files. Keep the media with the project when moving it.
- Import SVG shapes and Lottie animations. Export supported Lottie features, a still,
  GIF, image sequences, sound, HEVC or ProRes. [Color processing](docs/color.md) is
  shared between preview and export. Movie delivery is Rec. 709 SDR.

## Feedback and development

Phasma is a personal project by **Braylin**. **Issues are welcome. I don’t accept pull requests.**

[Open an issue](https://github.com/Braylindorf/Phasma/issues/new/choose) to share feedback or
[report a bug](https://github.com/Braylindorf/Phasma/issues/new?template=bug.yml) with steps to
reproduce it. For security problems, follow the [security policy](SECURITY.md).

You’re free to fork Phasma under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE)
for credits, [Contributing](CONTRIBUTING.md) for local checks and
[Benchmarks](Benchmarks/README.md) for the reference compositions.
