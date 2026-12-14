# Color in Phasma

The release pins [PrismColor 1.0.0](https://github.com/Braylindorf/PrismColor/tree/v1.0.0)
in [Package.swift](../Package.swift) and [Package.resolved](../Package.resolved).
The three libraries serve the same picture in the viewer, RAM preview and render queue.

## From footage to the working picture

1. PrismColorVideo reads Core Media tags. PhasmaCore maps the signal to the existing
   `ColorInfo` fields. Missing tags default to Rec. 601 for SD or Rec. 709 for HD.
   Interpret Footage can override primaries and transfer independently. Proxies retain
   the source tags. The decoded pixel format determines packing and range.
2. Metal reads the decoder’s IOSurface. `SourceConversion` uses Prism’s video fetch,
   chroma siting and signal matrix for native frames. For other encodings, `PrismInput`
   runs a fused PrismColorMetal kernel with the signal, alpha policy and conversion plan.
   It converts sRGB, P3 and wide-gamut sources to Rec. 709. BT.2390 maps HDR to a
   100 cd/m² SDR target. PQ uses the mastering peak when present, up to 10,000 cd/m².
   HLG uses a 1,000 cd/m² reference display.
3. Layers use premultiplied half-float RGBA. Straight pixels are associated before
   spatial filtering. The default blend domain uses BT.709 code values. Linear blends
   use Prism’s transfer curve with a sign extension for negative working values.
   The pixel inspector uses the same conversion as the viewer.

## Effects and delivery

`PrismGrade` maps animated controls to primary corrections, lift/gamma/gain, clamped
ASC CDL input levels, chroma keying and spill suppression. Metal receives coefficients
for the current draw. Exposure and white balance alone use a matrix derived from the
same linear grade. Phasma handles animation, masks, layer order, spatial filters,
the tonal region controls and effect recipes such as Tint and Channel Mixer.

Screen Balance adjusts the gamma of the Prism key’s transition from 0.5 to 2, with
a linear edge at 50%. Gain and the two clip controls then refine the matte. A neutral
screen color bypasses chroma removal because it has no key direction.

Curves sample Prism monotone splines. For older curves above 32 points the renderer
samples the handles down to the engine limit while keeping the endpoints. The saved
points stay intact. Apply Color LUT keeps the original cube text in the project and
uses Prism’s domain handling, shapers and tetrahedral 3D interpolation. The import
limit is 16 MiB.

For video, Prism supplies the matrix, quantization range and Rec. 709 tags.
Phasma packs centered 4:2:0 chroma and 8-bit or 10-bit luma directly into the encoder
planes. RGB surfaces use full range and the identity matrix. The viewer and movie
output target Rec. 709 SDR. OpenEXR is a separate linear image export.

## Changing the engine version

Review Prism’s changes and notices, update the exact dependency, run
`swift package resolve` and review the lockfile. Update the pin check in
`scripts/source-release.py` with the reviewed version and revision.
Run [the development checks](../CONTRIBUTING.md),
including PrismVideoTests, LumetriTests, EffectsPixelTests, InterpretedMediaTests and
the reference compositions. Compare a copy of an older project before delivery.
