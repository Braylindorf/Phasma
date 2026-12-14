import CoreGraphics
import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

func withSVG<T>(_ data: Data, _ body: (URL) throws -> T) throws -> T {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("phasma-svg-\(UUID()).svg")
    defer { try? FileManager.default.removeItem(at: url) }
    try data.write(to: url)
    return try body(url)
}

func withSVG<T>(_ xml: String, _ body: (URL) throws -> T) throws -> T {
    try withSVG(Data(xml.utf8), body)
}

func importSVG(_ xml: String) throws -> SVGImport {
    try withSVG(xml) { try checkedSVG($0) }
}

func checkedSVG(_ url: URL) throws -> SVGImport {
    #expect(SVG.isArtwork(at: url))
    let result = try SVG.importArtwork(at: url, frameRate: .fps24, duration: MediaTime(seconds: 3))
    var project = Project()
    project.compositions = result.compositions
    #expect(project.validate().isEmpty)
    #expect(result.compositions.first?.id == result.compositionID)
    #expect(result.compositions.allSatisfy {
        $0.frameRate == .fps24 && $0.duration == MediaTime(seconds: 3)
            && $0.layers.allSatisfy { $0.startTime == .zero && $0.inPoint == .zero && $0.outPoint == MediaTime(seconds: 3) }
    })
    return result
}

func svgItems(_ layer: Layer) -> [ShapeItem] {
    guard case .shape(let data) = layer.source else { return [] }
    func flat(_ items: [ShapeItem]) -> [ShapeItem] { items.flatMap { [$0] + flat($0.items) } }
    return flat(data.contents)
}

@Suite struct SVGImportTests {
    @Test(arguments: ["96px", "72pt", "25.4mm", "2.54cm", "1in", "96", "100%"])
    func viewportUnits(_ width: String) throws {
        let svg = try importSVG("""
        <svg width="\(width)" height="50%" viewBox="10 20 96 64" preserveAspectRatio="none">
          <rect x="10" y="20" width="96" height="64"/>
        </svg>
        """)
        let main = try #require(svg.compositions.first)
        #expect(main.size == PixelSize(width: 96, height: 32))
        let group = try #require(main.layers.first.flatMap { svgItems($0).first })
        #expect(group.property("position")?.base.vec2 == Vec2(-10, -10))
        #expect(group.property("scale")?.base.vec2 == Vec2(100, 50))
    }

    @Test func allViewportAlignments() throws {
        for (x, fx) in [("Min", 0.0), ("Mid", 0.5), ("Max", 1.0)] {
            for (y, fy) in [("Min", 0.0), ("Mid", 0.5), ("Max", 1.0)] {
                for (mode, scale) in [("meet", 2.0), ("slice", 4.0)] {
                    let svg = try importSVG("""
                    <svg width="80" height="80" viewBox="10 20 40 20" preserveAspectRatio="x\(x)Y\(y) \(mode)">
                      <rect x="10" y="20" width="10" height="10"/>
                    </svg>
                    """)
                    let item = try #require(svg.compositions.first?.layers.first.flatMap { svgItems($0).first })
                    #expect(item.property("scale")?.base.vec2 == Vec2(100 * scale, 100 * scale))
                    #expect(item.property("position")?.base.vec2 ==
                            Vec2((80 - 40 * scale) * fx - 10 * scale, (80 - 20 * scale) * fy - 20 * scale))
                }
            }
        }
    }

    @Test func compactPathGrammarAndReflectedControls() throws {
        let result = try importSVG("""
        <svg viewBox="0 0 100 100">
          <path d="M1.5.5-2 3h4V7l2-1c2 0 3 1 4 2s3 2 4 0Q19 3 20 9t4 2z m3 4 H8 v3 L9 9"/>
        </svg>
        """)
        let layer = try #require(result.compositions.first?.layers.first)
        let path = try #require(svgItems(layer).first { $0.type == .path }?.property("path")?.base.path)
        let a = path.contours[0], b = path.contours[1]
        #expect(a.isClosed)
        #expect(!b.isClosed)
        #expect(a.vertices.map(\.point) == [Vec2(1.5, 0.5), Vec2(-2, 3), Vec2(2, 3), Vec2(2, 7), Vec2(4, 6),
                                            Vec2(8, 8), Vec2(12, 8), Vec2(20, 9), Vec2(24, 11)])
        #expect(b.vertices.map(\.point) == [Vec2(4.5, 4.5), Vec2(8, 4.5), Vec2(8, 7.5), Vec2(9, 9)])
        #expect(a.vertices[4].outTangent == Vec2(2, 0))
        #expect(a.vertices[5].inTangent == Vec2(-1, -1))
        #expect(a.vertices[5].outTangent == Vec2(1, 1))
        #expect(abs(a.vertices[7].outTangent.x - 2.0 / 3) < 1e-12)
        #expect(a.vertices[7].outTangent.y == 4)
        #expect(abs(a.vertices[7].inTangent.x + 2.0 / 3) < 1e-12)
        #expect(a.vertices[7].inTangent.y == -4)
    }

    @Test func arcsTrackTheirParametricEllipses() throws {
        let svg = try importSVG("""
        <svg viewBox="0 0 1800 1800" width="3600" height="3600">
          <path d="M1400 900 A500 300 0 011400 900 A500 300 0 01400 900 a500 300 0 011000 0 z"/>
          <path id="reverse" d="M1400 900 A100 60 0 10400 900"/>
          <path id="zero-radius" d="M5 4 a3 0 40 01-3-2"/>
          <path id="rotated" d="M900 1400 A500 300 90 01 900 400"/>
        </svg>
        """)
        let layers = try #require(svg.compositions.first?.layers)
        func path(_ name: String) throws -> BezierPath {
            let layer = try #require(layers.first { $0.name == name })
            return try #require(svgItems(layer).first { $0.type == .path }?.property("path")?.base.path)
        }
        let ellipse = try #require(path("Path 1").contours.first)
        #expect(ellipse.isClosed)
        #expect(ellipse.vertices.first?.point == Vec2(1400, 900))
        #expect(ellipse.segmentCount > 4)
        #expect(ellipse.vertices[0].outTangent.y > 0)
        #expect(abs(ellipse.vertices[0].outTangent.x) < 1e-10)
        let rotated = try #require(path("rotated").contours.first)
        for (contour, radii) in [(ellipse, Vec2(500, 300)), (rotated, Vec2(300, 500))] {
            for i in 0..<contour.segmentCount {
                let s = contour.segment(i)
                for tick in 0...24 {
                    let t = Double(tick) / 24, u = 1 - t
                    let p = s.p0 * (u * u * u) + s.p1 * (3 * u * u * t) + s.p2 * (3 * u * t * t) + s.p3 * (t * t * t)
                    let v = (p - Vec2(900, 900)) / radii
                    let errorBound = abs(hypot(v.x, v.y) - 1) * 2 * max(radii.x, radii.y)
                    #expect(errorBound < 0.01)
                }
            }
        }
        let reverse = try #require(path("reverse").contours.first)
        #expect(reverse.vertices[0].outTangent.y < 0)
        #expect(reverse.vertices.last?.point == Vec2(400, 900))
        let zero = try path("zero-radius")
        #expect(zero.contours[0].vertices == [PathVertex(x: 5, y: 4), PathVertex(x: 2, y: 2)])
    }

    @Test func illustratorCSSAndLayerNames() throws {
        let result = try importSVG("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "file:///no-such-svg.dtd">
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 60 40">
        <defs><style><![CDATA[
          /* Adobe Illustrator-style classes */
          rect, ellipse { fill: pink; }
          .cls-1 { fill: currentColor; stroke-width: 3; stroke: #123; }
          .cls-2 { opacity: .8; }
          #details { fill: hsl(240, 100%, 50%) !important; }
        ]]></style></defs>
        <g id="Layer_1" data-name="Badge" color="rebeccapurple" fill-opacity=".8">
          <rect id="body" class="cls-1" fill="red" width="20" height="10" rx="2"/>
          <ellipse id="details" class="cls-1 cls-2" cx="26" cy="20" rx="9" ry="6"
                   style="fill: lime; stroke: rgba(0,255,0,.4); stroke-dasharray: 3 5; stroke-dashoffset: -2"/>
        </g>
        <path fill="#11223380" d="M0 30H40V38H0Z"><title>Baseline</title></path>
        </svg>
        """)
        #expect(result.warnings.isEmpty)
        let layers = try #require(result.compositions.first?.layers)
        #expect(layers.map(\.name) == ["Baseline", "Badge"])
        let items = svgItems(layers[1])
        #expect(items.first?.name == "Badge")
        #expect(items.first?.items.map(\.name) == ["details", "body"])
        let fills = items.filter { $0.type == .fill }
        let strokes = items.filter { $0.type == .stroke }
        #expect(fills[0].property("color")?.base.color == RGBAColor(red: 0, green: 0, blue: 1))
        #expect(fills[1].property("color")?.base.color == RGBAColor(red: 0.4, green: 0.2, blue: 0.6))
        #expect(fills.map { $0.property("opacity")?.base.number } == [80, 80])
        #expect(strokes[0].property("color")?.base.color == RGBAColor(red: 0, green: 1, blue: 0, alpha: 0.4))
        #expect(strokes[0].property("dash")?.base.number == 3)
        #expect(strokes[0].property("gap")?.base.number == 5)
        #expect(strokes[0].property("dashOffset")?.base.number == -2)
        #expect(strokes[1].property("width")?.base.number == 3)
        #expect(items.contains { $0.type == .ellipse })
        #expect(items.first { $0.type == .rectangle }?.property("roundness")?.base.number == 2)
        #expect(svgItems(layers[0]).first { $0.type == .fill }?.property("color")?.base.color?.alpha == 128.0 / 255)
    }

    @Test func inkscapeAndSketchNamespacesAndTransforms() throws {
        let result = try importSVG("""
        <s:svg xmlns:s="http://www.w3.org/2000/svg"
             xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape"
             xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd"
             xmlns:sketch="http://www.bohemiancoding.com/sketch/ns" viewBox="0 0 64 64">
          <sodipodi:namedview id="namedview"/>
          <s:g id="layer1" inkscape:label="Mark" transform="translate(20 10) scale(2 -3)"
             style="fill:none;stroke:rgb(100% 0% 0% / 75%);stroke-linecap:round;stroke-linejoin:bevel">
            <s:g id="sketch-group" sketch:type="MSLayerGroup" transform="rotate(90,5,5) skewY(10)">
              <s:polygon points="1,2 3,4 7,2"/>
            </s:g>
          </s:g>
        </s:svg>
        """)
        #expect(result.warnings.isEmpty)
        let layer = try #require(result.compositions.first?.layers.first)
        #expect(layer.name == "Mark")
        let items = svgItems(layer)
        #expect(items[0].property("position")?.base.vec2 == Vec2(20, 10))
        #expect(items[0].property("position")?.isSpatial == true)
        #expect(items[0].property("scale")?.base.vec2 == Vec2(200, -300))
        let inner = modelGroupTransform(items[1])
        let p = CGPoint(x: 2, y: 3).applying(inner)
        #expect(abs(p.x - (7 - 2 * tan(.pi / 18))) < 1e-10)
        #expect(abs(p.y - 2) < 1e-10)
        let stroke = try #require(items.first { $0.type == .stroke })
        #expect(stroke.property("color")?.base.color == RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.75))
        #expect(stroke.property("lineCap")?.base.choice == 1)
        #expect(stroke.property("lineJoin")?.base.choice == 2)
    }

    @Test func symbolInstancesAndGradientCoordinates() throws {
        let result = try importSVG("""
        <svg xmlns:link="http://www.w3.org/1999/xlink" viewBox="0 0 100 80">
          <use id="sample" link:href="#chip" x="10" y="20" width="24" height="24" color="orange"/>
          <use id="second" href="#chip" x="50" y="20" width="20" height="20"/>
          <rect id="object" x="20" y="40" width="40" height="20" fill="url(#objectGradient)"/>
          <rect id="user" width="20" height="10" fill="url(#inherited)"/>
          <defs>
            <symbol id="chip" viewBox="5 10 12 12"><rect x="5" y="10" width="12" height="12" fill="currentColor"/></symbol>
            <linearGradient id="base" gradientUnits="userSpaceOnUse" x1="10%" y1="5" x2="20" y2="5" color="red">
              <stop stop-color="currentColor"/><stop offset="100%" style="stop-color:#00f;stop-opacity:.5"/>
            </linearGradient>
            <linearGradient id="inherited" href="#base" color="lime" gradientTransform="translate(5 2) scale(2 3)"/>
            <linearGradient id="objectGradient" x2="100%" y2="100%">
              <stop offset=".6" stop-color="green"/><stop offset=".3" stop-color="yellow"/>
            </linearGradient>
          </defs>
        </svg>
        """)
        #expect(result.warnings.isEmpty)
        let layers = try #require(result.compositions.first?.layers)
        #expect(layers.map(\.name) == ["user", "object", "second", "sample"])
        let user = try #require(svgItems(layers[0]).first { $0.type == .gradientFill })
        #expect(user.property("startPoint")?.base.vec2 == Vec2(25, 17))
        #expect(user.property("endPoint")?.base.vec2 == Vec2(45, 17))
        #expect(user.property("colors")?.base.gradient?.stops.first?.color == RGBAColor(red: 0, green: 1, blue: 0))
        #expect(user.property("colors")?.base.gradient?.stops.last?.color.alpha == 0.5)
        let object = try #require(svgItems(layers[1]).first { $0.type == .gradientFill })
        #expect(object.property("startPoint")?.base.vec2 == Vec2(20, 40))
        let end = try #require(object.property("endPoint")?.base.vec2)
        #expect(abs(end.x - 36) < 1e-10)
        #expect(abs(end.y - 72) < 1e-10)
        #expect(object.property("colors")?.base.gradient?.stops.map(\.offset) == [0.6, 0.6])
        let sample = svgItems(layers[3])
        #expect(sample[0].property("position")?.base.vec2 == Vec2(10, 20))
        #expect(sample[1].property("position")?.base.vec2 == Vec2(-10, -20))
        #expect(sample[1].property("scale")?.base.vec2 == Vec2(200, 200))
        #expect(sample.first { $0.type == .fill }?.property("color")?.base.color ==
                RGBAColor(red: 1, green: 165.0 / 255, blue: 0))
    }

    @Test func freshIDsAndStableModel() throws {
        let xml = """
        <svg id="Artwork" viewBox="0 0 80 64">
          <g id="logo" opacity=".5">
            <rect x="0" y="0" width="30" height="20"/>
            <rect x="10" y="0" width="30" height="20" clip-path="url(#compound)"/>
          </g>
          <defs><clipPath id="compound"><rect width="20" height="30"/><circle cx="24" cy="10" r="4"/></clipPath></defs>
        </svg>
        """
        let a = try withSVG(xml) { url in (try checkedSVG(url), try checkedSVG(url)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func model(_ result: SVGImport) throws -> (String, Set<String>) {
            let data = try encoder.encode(result.compositions)
            let encoded = String(decoding: data, as: UTF8.self)
            let pattern = #"[0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12}"#
            let regex = try NSRegularExpression(pattern: pattern)
            var ids: [String: String] = [:]
            var text = encoded
            for match in regex.matches(in: encoded, range: NSRange(encoded.startIndex..., in: encoded)) {
                let range = try #require(Range(match.range, in: encoded))
                let id = String(encoded[range])
                if ids[id] == nil {
                    let replacement = "UUID_\(ids.count)"
                    ids[id] = replacement
                    text = text.replacingOccurrences(of: id, with: replacement)
                }
            }
            return (text, Set(ids.keys))
        }
        let first = try model(a.0), second = try model(a.1)
        #expect(first.0 == second.0)
        #expect(first.1.isDisjoint(with: second.1))
        #expect(first.1.count > 10)
    }

    @Test func rejectedDocumentsAndBoundedExpansion() throws {
        let doubling = (0...16).map { i in
            i == 0 ? #"<g id="g0"><path d="M0 0L1 1"/></g>"#
            : ##"<g id="g\##(i)"><use href="#g\##(i-1)"/><use href="#g\##(i-1)"/></g>"##
        }.joined()
        let invalid = [
            "<svg><g>", "<not-svg><!-- <svg> --></not-svg>", "<svg xmlns='urn:unrelated'/>",
            "<svg width='4wombats' height='40'/>", "<svg width='1e309' height='40'/>",
            "<svg>" + String(repeating: "<g/>", count: 100_000) + "</svg>",
            "<!DOCTYPE svg [<!ENTITY bad SYSTEM 'file:///etc/passwd'>]><svg><title>&bad;</title></svg>",
            "<svg><defs>" + doubling + "</defs><use href='#g16'/></svg>",
        ]
        for xml in invalid {
            try withSVG(xml) { url -> Void in
                #expect(throws: PhasmaError.self) { _ = try SVG.importArtwork(at: url) }
            }
        }
        let utf16 = try #require("<?xml version='1.0' encoding='UTF-16'?><svg viewBox='0 0 20 20'><circle r='3'/></svg>".data(using: .utf16))
        try withSVG(utf16) { _ = try checkedSVG($0) }
    }

    @Test func malformedElementsWarnAndPreserveValidArtwork() throws {
        let result = try importSVG("""
        <svg width="80" height="64">
          <path id="bad-command" d="M1 2R4 3"/>
          <path id="non-finite" d="M0 0 L1e400 5"/>
          <path id="oversize" d="M0 0 \(String(repeating: "9 9 ", count: 150_000))"/>
          <use id="cycle" href="#cycle"/>
          <use id="external" href="external.svg#shape"/>
          <rect id="keep" width="20" height="20" fill="url(#g) #ff0000" filter="url(#f)" mix-blend-mode="multiply"
                marker-start="url(#m)" mask="url(#mask)"/>
          <defs><linearGradient id="g" href="#g"/><pattern id="tile"/><marker id="m"/></defs>
          <image id="photo"/><text id="type"/><foreignObject id="html"/><animate id="motion"/>
          <rect id="dense" width="30" height="10" stroke="blue" stroke-dasharray="1e-9 1e-9">
            <animateTransform id="nested-motion"/>
          </rect>
        </svg>
        """)
        for text in ["bad-command", "non-finite", "oversize", "cyclic", "external", "gradient", "filter", "mix-blend-mode",
                     "marker-start", "mask", "tile", "photo", "type", "html", "motion", "nested-motion", "too dense"] {
            #expect(result.warnings.contains { $0.contains(text) })
        }
        #expect(Set(result.warnings).count == result.warnings.count)
        let layers = try #require(result.compositions.first?.layers)
        #expect(layers.map(\.name) == ["dense", "keep"])
        #expect(svgItems(layers[0]).contains { $0.type == .fill })
        #expect(!svgItems(layers[0]).contains { $0.type == .stroke })
        #expect(svgItems(layers[1]).first { $0.type == .fill }?.property("color")?.base.color ==
                RGBAColor(red: 1, green: 0, blue: 0))
    }

    @Test func unsupportedFocalPointAndSpreadWarnByGradientID() throws {
        let result = try importSVG("""
        <svg width="80" height="64">
          <defs>
            <radialGradient id="focus" gradientUnits="userSpaceOnUse" cx="20" cy="20" r="18" fx="25"
                            spreadMethod="reflect">
              <stop stop-color="white"/><stop offset="1" stop-color="black"/>
            </radialGradient>
          </defs>
          <circle cx="20" cy="20" r="14" fill="none" stroke="url(#focus)" stroke-width="4"/>
        </svg>
        """)
        #expect(result.warnings.count == 2)
        #expect(result.warnings.allSatisfy { $0.contains("focus") })
        let layer = try #require(result.compositions.first?.layers.first)
        let stroke = try #require(svgItems(layer).first { $0.type == .gradientStroke })
        #expect(stroke.property("startPoint")?.base.vec2 == Vec2(20, 20))
        #expect(stroke.property("endPoint")?.base.vec2 == Vec2(38, 20))
        #expect(stroke.property("width")?.base.number == 4)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_SVG_BENCH"] == "1"))
    func import2000Paths() throws {
        let contents = (0..<2_000).map { i in
            let x = i % 100 * 10, y = i / 100 * 20
            return """
            <path class="logo" d="M\(x) \(y) h9 q2 4 -1 8 c-2 2 -3 5 -7 8z"/>
            """
        }.joined()
        let svg = """
        <svg viewBox="0 0 1000 400"><style>.logo {fill:#7623ff;stroke:#041525;stroke-width:.3}</style>
        \(contents)</svg>
        """
        try withSVG(svg) { url in
            let start = ContinuousClock.now
            let imported = try SVG.importArtwork(at: url)
            let span = start.duration(to: .now)
            let components = span.components
            let ms = Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
            print("SVG 2,000 paths: \(ms) ms")
            #expect(imported.compositions.first?.layers.count == 2_000)
            #expect(imported.warnings.isEmpty)
            var project = Project()
            project.compositions = imported.compositions
            #expect(project.validate().isEmpty)
        }
    }
}
