import CoreGraphics
import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

private let red = RGBAColor(red: 1, green: 0, blue: 0)
private let blue = RGBAColor(red: 0, green: 0, blue: 1)

@Suite struct SVGPictureTests {
    private func compare(_ name: String, _ artwork: String, sizing: String = #"width="80" height="64""#,
                         expected: (CGContext) throws -> Void) throws -> (SVGImport, CGContext) {
        let result = try importSVG("<svg \(sizing)>\(artwork)</svg>")
        #expect(result.warnings.isEmpty)
        let actual = try SVGReferenceDrawing(result: result).rendered()
        let reference = try svgBitmap(PixelSize(width: actual.width, height: actual.height))
        try expected(reference)
        try expectSVGPicture(actual, matches: reference, name: name)
        return (result, actual)
    }

    @Test func basicShapesAndPaintOrder() throws {
        let (result, _) = try compare("01-primitives", """
        <rect id="back" x="8" y="12" width="48" height="34" fill="#f00"/>
        <ellipse id="front" cx="46" cy="43" rx="18" ry="12" fill="#00f"/>
        """) { c in
            c.setFillColor(svgColor(red))
            c.fill(CGRect(x: 8, y: 12, width: 48, height: 34))
            c.setFillColor(svgColor(blue))
            c.fillEllipse(in: CGRect(x: 28, y: 31, width: 36, height: 24))
        }
        #expect(result.compositions.first?.layers.map(\.name) == ["front", "back"])
    }

    @Test func compoundEvenOddPath() throws {
        _ = try compare("02-compound", """
        <path fill="#00f" fill-rule="evenodd" d="M6 6 H74 V58 H6 Z M25 21 H55 V43 H25 Z"/>
        """) { c in
            c.addRect(CGRect(x: 6, y: 6, width: 68, height: 52))
            c.addRect(CGRect(x: 25, y: 21, width: 30, height: 22))
            c.setFillColor(svgColor(blue))
            c.fillPath(using: .evenOdd)
        }
    }

    @Test func cubicAndQuadratic() throws {
        _ = try compare("03-curves", """
        <path fill="#f00" d="M8 10 Q20 46 32 10 C40 22 56 28 68 52 L8 52 Z"/>
        """) { c in
            c.move(to: CGPoint(x: 8, y: 10))
            c.addQuadCurve(to: CGPoint(x: 32, y: 10), control: CGPoint(x: 20, y: 46))
            c.addCurve(to: CGPoint(x: 68, y: 52), control1: CGPoint(x: 40, y: 22), control2: CGPoint(x: 56, y: 28))
            c.addLine(to: CGPoint(x: 8, y: 52))
            c.closePath()
            c.setFillColor(svgColor(red))
            c.fillPath()
        }
    }

    @Test func roundedRectAndOpenPolyline() throws {
        _ = try compare("04-rounded", """
        <rect x="6" y="16" width="36" height="32" rx="6" fill="#f00"/>
        <polyline points="50,12 69,32 50,52" fill="none" stroke="#00f" stroke-width="5"
           stroke-linecap="round" stroke-linejoin="bevel" stroke-dasharray="9 4" stroke-dashoffset="3"/>
        """) { c in
            c.setFillColor(svgColor(red))
            c.addPath(CGPath(roundedRect: CGRect(x: 6, y: 16, width: 36, height: 32),
                             cornerWidth: 6, cornerHeight: 6, transform: nil))
            c.fillPath()
            c.setStrokeColor(svgColor(blue))
            c.setLineWidth(5)
            c.setLineCap(.round)
            c.setLineJoin(.bevel)
            c.setLineDash(phase: 3, lengths: [9, 4])
            c.move(to: CGPoint(x: 50, y: 12))
            c.addLine(to: CGPoint(x: 69, y: 32))
            c.addLine(to: CGPoint(x: 50, y: 52))
            c.strokePath()
        }
    }

    @Test func nestedTransformsWithPivot() throws {
        _ = try compare("05-transforms", """
        <g transform="translate(49 19) scale(2 3)">
          <g transform="rotate(90 5 5) skewX(45)">
            <polygon points="2,2 9,2 9,10 3,10" fill="#00f"/>
          </g>
        </g>
        """) { c in
            // (x,y) -> (x+y,y) -> (10-y,x+y) -> (69-2y,19+3(x+y)).
            c.move(to: CGPoint(x: 65, y: 31))
            c.addLine(to: CGPoint(x: 65, y: 52))
            c.addLine(to: CGPoint(x: 49, y: 76))
            c.addLine(to: CGPoint(x: 49, y: 58))
            c.closePath()
            c.setFillColor(svgColor(blue))
            c.fillPath()
        }
    }

    @Test func generalShearBakesPathAndPaintGeometry() throws {
        let (result, _) = try compare("06-baked-shear", """
        <g transform="matrix(1 0 20 1 5 8)">
          <rect x="4" y=".5" width="22" height="2" fill="url(#gradient)"/>
        </g>
        <defs><linearGradient id="gradient" gradientUnits="userSpaceOnUse" x1="4" x2="26">
          <stop stop-color="#f00"/><stop offset="1" stop-color="#00f"/>
        </linearGradient></defs>
        """) { c in
            c.move(to: CGPoint(x: 19, y: 8.5))
            c.addLines(between: [CGPoint(x: 19, y: 8.5), CGPoint(x: 41, y: 8.5),
                                 CGPoint(x: 81, y: 10.5), CGPoint(x: 59, y: 10.5)])
            c.closePath()
            c.clip()
            // The projected start line is x − 20y = −151. Moving along its normal
            // by (22, −440)/401 reaches x − 20y = −129, the projected end line.
            c.drawLinearGradient(try svgRamp([red, blue], offsets: [0, 1]), start: CGPoint(x: 9, y: 8),
                                 end: CGPoint(x: 9 + 22.0 / 401, y: 8 - 440.0 / 401),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        let layer = try #require(result.compositions.first?.layers.first)
        let items = svgItems(layer)
        let path = try #require(items.first { $0.type == .path }?.property("path")?.base.path)
        #expect(path.contours[0].vertices.map(\.point) == [Vec2(19, 8.5), Vec2(41, 8.5), Vec2(81, 10.5), Vec2(59, 10.5)])
        #expect(items.filter { $0.type == .group }.allSatisfy { modelGroupTransform($0).isIdentity })
    }

    @Test func viewportAlignmentAndMeet() throws {
        _ = try compare("07-viewbox", """
        <rect x="10" y="20" width="20" height="10" fill="#00f"/>
        """, sizing: #"width="80" height="64" viewBox="10 20 40 20" preserveAspectRatio="xMaxYMax meet""#) { c in
            c.setFillColor(svgColor(blue))
            c.fill(CGRect(x: 0, y: 24, width: 40, height: 20))
        }
    }

    @Test func bboxLinearGradient() throws {
        _ = try compare("08-linear", """
        <rect x="10" y="12" width="60" height="34" fill="url(#linear)"/>
        <defs><linearGradient id="linear" x2="70%" y2="140%" gradientTransform="translate(.1 .2)">
          <stop stop-color="#f00"/><stop offset=".4" stop-color="#fff"/><stop offset="1" stop-color="#00f"/>
        </linearGradient></defs>
        """) { c in
            c.clip(to: CGRect(x: 10, y: 12, width: 60, height: 34))
            // In viewport pixels, the endpoint line has normal (7/600, 7/170)
            // and the two line constants are 0 and 0.7² + 1.4².
            let nx = 7.0 / 600, ny = 7.0 / 170
            let shift = (0.7 * 0.7 + 1.4 * 1.4) / (nx * nx + ny * ny)
            c.drawLinearGradient(try svgRamp([red, .white, blue], offsets: [0, 0.4, 1]),
                                 start: CGPoint(x: 16, y: 18.8), end: CGPoint(x: 16 + nx * shift, y: 18.8 + ny * shift),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    @Test func ellipticalObjectBoundingBoxRadialGradient() throws {
        _ = try compare("09-radial", """
        <rect x="10" y="12" width="60" height="34" fill="url(#radial)"/>
        <defs><radialGradient id="radial">
          <stop stop-color="#fff"/><stop offset="1" stop-color="#00f"/>
        </radialGradient></defs>
        """) { c in
            c.clip(to: CGRect(x: 10, y: 12, width: 60, height: 34))
            c.translateBy(x: 10, y: 12)
            c.scaleBy(x: 60, y: 34)
            let center = CGPoint(x: 0.5, y: 0.5)
            c.drawRadialGradient(try svgRamp([.white, blue], offsets: [0, 1]), startCenter: center, startRadius: 0,
                                 endCenter: center, endRadius: 0.5, options: [.drawsAfterEndLocation])
        }
    }

    @Test func figmaStyleClipAfterArtwork() throws {
        let (result, _) = try compare("10-clip-mask", """
        <g id="figma" clip-path="url(#clip0_2_5)" transform="translate(6 2)">
          <path fill="#f00" d="M0 0H72V60H0Z"/>
          <path fill="#00f" d="M20 10H55V55H20Z"/>
        </g>
        <defs><clipPath id="clip0_2_5"><rect x="10" y="16" width="46" height="32"/></clipPath></defs>
        """) { c in
            c.clip(to: CGRect(x: 16, y: 18, width: 46, height: 32))
            c.setFillColor(svgColor(red))
            c.fill(CGRect(x: 6, y: 2, width: 72, height: 60))
            c.setFillColor(svgColor(blue))
            c.fill(CGRect(x: 26, y: 12, width: 35, height: 45))
        }
        #expect(result.compositions.first?.layers.first?.masks.count == 1)
    }

    @Test func overlappingOpacityCompositesOnce() throws {
        let (result, raster) = try compare("11-opacity", """
        <g id="fade" opacity="0.5">
          <rect x="8" y="14" width="43" height="32" fill="black"/>
          <rect x="29" y="23" width="43" height="32" fill="black"/>
        </g>
        """) { c in
            c.setAlpha(0.5)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.setFillColor(svgColor(.black))
            c.fill(CGRect(x: 8, y: 14, width: 43, height: 32))
            c.fill(CGRect(x: 29, y: 23, width: 43, height: 32))
            c.endTransparencyLayer()
        }
        #expect(result.compositions.count == 2)
        let layer = try #require(result.compositions.first?.layers.first)
        #expect(layer.transform.opacity.base.number == 50)
        #expect(try svgPixel(raster, x: 32, y: 28) == svgPixel(raster, x: 12, y: 28))
        #expect(try svgPixel(raster, x: 32, y: 28).last == 128)
    }

    @Test func disjointOpacityDistributesToChildren() throws {
        let (result, _) = try compare("12-disjoint-opacity", """
        <g opacity=".5">
          <rect x="6" y="12" width="28" height="34" fill="#f00"/>
          <rect x="46" y="12" width="28" height="34" fill="#00f"/>
        </g>
        """) { c in
            c.setAlpha(0.5)
            c.setFillColor(svgColor(red))
            c.fill(CGRect(x: 6, y: 12, width: 28, height: 34))
            c.setFillColor(svgColor(blue))
            c.fill(CGRect(x: 46, y: 12, width: 28, height: 34))
        }
        #expect(result.compositions.count == 1)
        let layer = try #require(result.compositions.first?.layers.first)
        #expect(svgItems(layer).filter { $0.type == .group }.dropFirst().map { $0.property("opacity")?.base.number } == [50, 50])
    }

    @Test func nestedClipUsesMatteWithIndependentFillRule() throws {
        let (result, _) = try compare("13-clip-matte", """
        <g transform="translate(4 6)">
          <rect id="clipped" x="4" y="4" width="56" height="44" fill="#f00" clip-path="url(#clip)"/>
          <rect x="66" y="4" width="8" height="44" fill="#00f"/>
        </g>
        <defs><clipPath id="clip">
          <path clip-rule="evenodd" d="M4 4 H56 V44 H4 Z M14 14 H46 V34 H14 Z"/>
          <rect x="28" y="19" width="26" height="10"/>
        </clipPath></defs>
        """) { c in
            c.setFillColor(svgColor(red))
            c.addRect(CGRect(x: 8, y: 10, width: 52, height: 40))
            c.addRect(CGRect(x: 18, y: 20, width: 32, height: 20))
            c.fillPath(using: .evenOdd)
            c.fill(CGRect(x: 32, y: 25, width: 26, height: 10))
            c.setFillColor(svgColor(blue))
            c.fill(CGRect(x: 70, y: 10, width: 8, height: 44))
        }
        let sub = try #require(result.compositions.last)
        let clipped = try #require(sub.layers.first { $0.name == "clipped" })
        let matte = try #require(sub.layers.first { $0.id == clipped.matte?.layerID })
        #expect(clipped.masks.isEmpty)
        #expect(!matte.switches.isVisible)
        #expect(svgItems(matte).contains { $0.type == .fill && $0.property("fillRule")?.base.choice == 1 })
    }
    @Test func objectBoundingBoxClipAndComplexDashArray() throws {
        _ = try compare("14-clip-bbox-and-dashes", """
        <rect x="8" y="10" width="60" height="24" clip-path="url(#quarter)" fill="#f00"/>
        <line x1="8" y1="46" x2="72" y2="46" stroke="#00f" stroke-width="4" stroke-dasharray="8 4 2"
              stroke-dashoffset="2"/>
        <defs><clipPath id="quarter" clipPathUnits="objectBoundingBox"><rect x=".25" y=".25" width=".5" height=".5"/></clipPath></defs>
        """) { c in
            c.setFillColor(svgColor(red))
            c.fill(CGRect(x: 23, y: 16, width: 30, height: 12))
            c.setStrokeColor(svgColor(blue))
            c.setLineWidth(4)
            c.setLineDash(phase: 2, lengths: [8, 4, 2, 8, 4, 2])
            c.move(to: CGPoint(x: 8, y: 46))
            c.addLine(to: CGPoint(x: 72, y: 46))
            c.strokePath()
        }
    }

    @Test func largeShearBakesStrokeWithoutChangingItsWidth() throws {
        let (result, _) = try compare("15-baked-stroke", """
        <path d="M10 .5 L18 1.5" transform="matrix(1 0 20 1 5 18)"
              fill="none" stroke="#00f" stroke-width="1" stroke-linecap="square"/>
        """) { c in
            c.concatenate(CGAffineTransform(a: 1, b: 0, c: 20, d: 1, tx: 5, ty: 18))
            c.setStrokeColor(svgColor(blue))
            c.setLineWidth(1)
            c.setLineCap(.square)
            c.move(to: CGPoint(x: 10, y: 0.5))
            c.addLine(to: CGPoint(x: 18, y: 1.5))
            c.strokePath()
        }
        let layer = try #require(result.compositions.first?.layers.first)
        #expect(svgItems(layer).contains { $0.type == .fill })
        #expect(!svgItems(layer).contains { $0.type == .stroke })
    }

}
