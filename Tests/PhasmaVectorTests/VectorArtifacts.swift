import CoreGraphics
import Foundation
import ImageIO
import PhasmaCore
import Testing
import UniformTypeIdentifiers
@testable import PhasmaVector

@Suite struct VectorArtifacts {
    @Test func renderRepresentativeDrawLists() throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_VECTOR_PNG_DIR"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let paper = RGBAColor(red: 0.92, green: 0.95, blue: 1)
        let coral = RGBAColor(red: 1, green: 0.45, blue: 0.31)
        let mint = RGBAColor(red: 0.34, green: 0.87, blue: 0.79)
        let sky = RGBAColor(red: 0.44, green: 0.55, blue: 0.97)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: mint), GradientStop(offset: 1, color: sky)])
        let orbit = shape(.group, ["position": .vec2(Vec2(190, 151))], items: [
            shape(.ellipse, ["size": .vec2(Vec2(240, 176))]),
            shape(.trimPaths, ["start": .number(5), "end": .number(78), "offset": .number(28)]),
            shape(.gradientStroke, ["startPoint": .vec2(Vec2(-120, -50)), "endPoint": .vec2(Vec2(120, 70)),
                                    "colors": .gradient(gradient), "width": .number(5), "lineCap": .choice(1)]),
        ])
        let satellites = shape(.group, ["position": .vec2(Vec2(458, 155))], items: [
            shape(.rectangle, ["size": .vec2(Vec2(23, 68)), "position": .vec2(Vec2(0, -75)), "roundness": .number(11)]),
            shape(.fill, ["color": .color(mint)]),
            shape(.repeater, ["position": .vec2(.zero), "rotation": .number(30), "copies": .number(12), "endOpacity": .number(25)]),
        ])
        let star = shape(.group, ["position": .vec2(Vec2(190, 151))], items: [
            shape(.polystar, ["points": .number(5), "outerRadius": .number(63), "innerRadius": .number(28), "rotation": .number(18),
                              "outerRoundness": .number(20), "innerRoundness": .number(10)]),
            shape(.stroke, ["color": .color(coral), "width": .number(3), "lineJoin": .choice(1)]),
            shape(.fill, ["color": .color(RGBAColor(red: 0.46, green: 0.21, blue: 0.24))]),
        ])
        try render(VectorContents.drawList(shapes: [star, orbit, satellites]), to: url.appendingPathComponent("shapes.png"))

        let headline = TextDocument(text: "Vector Motion", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 69, fillColor: paper))
        let ramp = SampledTextAnimator.Selector(unit: .charactersExcludingSpaces, shape: .rampUp, randomizeOrder: false, values: [:])
        let wave = SampledTextAnimator.Selector(unit: .characters, shape: .triangle, randomizeOrder: false, values: [:])
        let animated = VectorContents.drawList(text: SampledText(document: headline, animators: [
            SampledTextAnimator(selectors: [ramp], values: ["fillColor": .color(mint), "position": .vec2(Vec2(0, 16))]),
            SampledTextAnimator(selectors: [wave], values: ["rotation": .number(-9), "scale": .vec2(Vec2(105, 112))]),
        ]))
        let subtitle = TextDocument(text: "Core Text outlines  ·  office  ·  שלום",
                                    style: TextStyle(fontName: "HelveticaNeue", fontSize: 25, fillColor: sky, tracking: 18))
        let detail = VectorContents.drawList(text: SampledText(document: subtitle))
        let sampleText = DrawList(nodes: moved(animated.nodes, by: Vec2(78, 147)) + moved(detail.nodes, by: Vec2(82, 222)))
        try render(sampleText, to: url.appendingPathComponent("text.png"))

        let launch = TextDocument(text: "Launch 🚀 day", style: TextStyle(fontSize: 66, fillColor: paper))
        let mixed = VectorContents.drawList(text: SampledText(document: launch, animators: [
            SampledTextAnimator(selectors: [wave], values: ["position": .vec2(Vec2(0, 10)), "rotation": .number(12)]),
        ]), rasterDensity: 2)
        let ellipse = shape(.group, ["position": .vec2(Vec2(320, 218)), "scale": .vec2(Vec2(160, 65)), "skew": .number(25)], items: [
            shape(.ellipse, ["size": .vec2(Vec2(250, 120))]),
            shape(.gradientFill, ["type": .choice(1), "endPoint": .vec2(Vec2(95, 0)), "colors": .gradient(gradient)]),
        ])
        try render(DrawList(nodes: moved(mixed.nodes, by: Vec2(88, 125)) + VectorContents.drawList(shapes: [ellipse]).nodes),
                   to: url.appendingPathComponent("emoji-and-ellipse.png"))
        let closed = BezierPath.ellipse(in: Rect(x: 60, y: 45, width: 225, height: 200))
        let open = BezierPath(vertices: [PathVertex(x: 335, y: 185), PathVertex(x: 575, y: 185)], isClosed: false)
        let label = TextDocument(text: "TEXT ALONG A PATH", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 29, fillColor: paper))
        let round = SampledText(document: label, pathOptions: SampledTextPath(path: closed, firstMargin: 610))
        let crop = SampledText(document: label, pathOptions: SampledTextPath(path: open, firstMargin: 120))
        func stroke(_ path: BezierPath, color: RGBAColor) -> DrawNode {
            .fill(DrawFill(path: path.stroked(width: 1.5), paint: .solid(color)))
        }
        let caret = try #require(TextLayout.pathEditingGeometry(for: round)?.caret(at: 5))
        let line = BezierPath(vertices: [PathVertex(caret.top), PathVertex(caret.bottom)], isClosed: false)
        let textPathNodes = [stroke(closed, color: sky), stroke(open, color: sky)] +
            VectorContents.drawList(text: round).nodes + VectorContents.drawList(text: crop).nodes + [stroke(line, color: mint)]
        try render(DrawList(nodes: textPathNodes), to: url.appendingPathComponent("text-on-path.png"))
    }

    @Test func roundTwoWarmEmojiAndBlur() {
        guard ProcessInfo.processInfo.environment["PHASMA_A3_BENCH"] == "1" else { return }
        let document = TextDocument(text: String(repeating: "Phasma 🚀X ", count: 50),
                                    style: TextStyle(fontSize: 24), boxSize: Vec2(640, 1000))
        #expect(document.text.count == 500)
        let ramp = SampledTextAnimator.Selector(unit: .characters, shape: .rampUp, randomizeOrder: false, values: [:])
        var phase = 0.0
        measure("A3 500 characters with emoji and per-character blur, warm layout and glyphs") {
            phase += 1
            let blur = SampledTextAnimator(selectors: [ramp], values: [
                "blur": .vec2(Vec2(2, 4)), "position": .vec2(Vec2(0, phase)),
            ])
            return VectorContents.drawList(text: SampledText(document: document, animators: [blur])).nodes.count
        }
    }

    @Test func measureReleaseThroughput() {
        guard ProcessInfo.processInfo.environment["PHASMA_VECTOR_BENCH"] == "1" else { return }
        let circles = (0..<2500).flatMap { index in
            BezierPath.ellipse(in: Rect(x: Double(index % 50) * 90, y: Double(index / 50) * 90, width: 70, height: 54)).contours
        }
        let geometry = BezierPath(contours: circles)
        var buffer: [Vec2] = []
        buffer.reserveCapacity(100_000)
        measure("flatten 10,000 cubic segments @ 0.25 px") {
            buffer.removeAll(keepingCapacity: true)
            geometry.flattened(tolerance: 0.25, into: &buffer)
            return buffer.count
        }
        let sample = BezierPath(contours: Array(circles.prefix(250)))
        measure("stroke 1,000 cubic segments @ 6 px") {
            sample.stroked(width: 6, cap: .round, join: .round).vertexCount
        }
        measure("trim 1,000 cubic segments, 12–72% with 0.48 turn offset") {
            sample.trimmed(start: 0.12, end: 0.72, offset: 0.48).vertexCount
        }
        let paths = (0..<50).map { i in
            shape(.ellipse, ["size": .vec2(Vec2(30, 22)), "position": .vec2(Vec2(Double(i % 10) * 32, Double(i / 10) * 28))])
        }
        let stack = paths + [shape(.fill), shape(.repeater, ["copies": .number(20), "scale": .vec2(Vec2(98, 98)),
                                                            "position": .vec2(Vec2(2, 4)), "rotation": .number(2)])]
        measure("shape draw list, 50 paths × 20 copies") {
            Int(VectorContents.drawList(shapes: stack).bounds.width)
        }
        let document = TextDocument(text: String(repeating: "Phasma XY ", count: 50),
                                    style: TextStyle(fontName: "HelveticaNeue", fontSize: 24), boxSize: Vec2(640, 1000))
        let ramp = SampledTextAnimator.Selector(unit: .characters, shape: .rampUp, randomizeOrder: false, values: [:])
        let wave = SampledTextAnimator.Selector(unit: .words, shape: .triangle, randomizeOrder: true, values: ["randomSeed": .number(7)])
        measure("500-character Core Text layout, warm outlines") { TextLayout(document).glyphs.count }
        var phase = 0.0
        measure("500 characters, two changing animators, warm layout") {
            phase += 1
            let text = SampledText(document: document, animators: [
                SampledTextAnimator(selectors: [ramp], values: ["position": .vec2(Vec2(0, phase)), "opacity": .number(85)]),
                SampledTextAnimator(selectors: [wave], values: ["rotation": .number(phase), "fillColor": .color(.black)]),
            ])
            return VectorContents.drawList(text: text).nodes.count
        }
    }
}

private func measure(_ label: String, operation: () -> Int) {
    for _ in 0..<3 { _ = operation() }
    var milliseconds: [Double] = []
    var checksum = 0
    for _ in 0..<30 {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = operation()
        let end = DispatchTime.now().uptimeNanoseconds
        checksum += value
        milliseconds.append(Double(end - start) / 1_000_000)
    }
    let sorted = milliseconds.sorted()
    print("[vector bench] \(label) median \(String(format: "%.3f", sorted[sorted.count / 2])) ms " +
          "p95 \(String(format: "%.3f", sorted[28])) ms (n=30, checksum=\(checksum))")
}

private func moved(_ nodes: [DrawNode], by offset: Vec2) -> [DrawNode] {
    nodes.map { node in
        switch node {
        case .fill(var fill):
            fill.path = fill.path.translated(by: offset)
            return .fill(fill)
        case .group(let opacity, let blend, let children):
            return .group(opacity: opacity, blendMode: blend, children: moved(children, by: offset))
        case .blurred(let radius, let children):
            return .blurred(radius: radius, children: moved(children, by: offset))
        case .clipped(let rect, let children):
            return .clipped(rect: Rect(x: rect.x + offset.x, y: rect.y + offset.y, width: rect.width, height: rect.height),
                            children: moved(children, by: offset))
        case .image(var image):
            image.transform = .translation(Vec3(offset.x, offset.y, 0)) * image.transform
            return .image(image)
        }
    }
}

private func render(_ list: DrawList, to url: URL) throws {
    let image = try rasterize(list)
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
}

private func rasterize(_ list: DrawList) throws -> CGImage {
    let width = 640, height = 300
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.translateBy(x: 0, y: Double(height))
    context.scaleBy(x: 1, y: -1)
    func paint(_ nodes: [DrawNode]) {
        for node in nodes {
            context.saveGState()
            switch node {
            case .fill(let fill):
                context.setAlpha(fill.opacity)
                context.addPath(fill.path.cgPath)
                let rule: CGPathFillRule = fill.fillRule == .evenOdd ? .evenOdd : .winding
                switch fill.paint {
                case .solid(let color):
                    context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
                    context.fillPath(using: rule)
                case .linearGradient(let ramp, let start, let end):
                    context.clip(using: rule)
                    if let gradient = cgGradient(ramp, space: colorSpace) {
                        context.drawLinearGradient(gradient, start: CGPoint(x: start.x, y: start.y),
                                                   end: CGPoint(x: end.x, y: end.y), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    }
                case .radialGradient(let ramp, let center, let radius):
                    context.clip(using: rule)
                    let p = CGPoint(x: center.x, y: center.y)
                    if let gradient = cgGradient(ramp, space: colorSpace) {
                        context.drawRadialGradient(gradient, startCenter: p, startRadius: 0, endCenter: p,
                                                   endRadius: radius, options: [.drawsAfterEndLocation])
                    }
                case .ellipticalGradient(let ramp, let center, let xAxis, let yAxis):
                    context.clip(using: rule)
                    // A unit circle carried onto the ellipse by its two conjugate radii.
                    context.concatenate(CGAffineTransform(a: xAxis.x, b: xAxis.y, c: yAxis.x, d: yAxis.y, tx: center.x, ty: center.y))
                    if let gradient = cgGradient(ramp, space: colorSpace) {
                        context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero,
                                                   endRadius: 1, options: [.drawsAfterEndLocation])
                    }
                }
            case .group(let opacity, _, let children):
                context.setAlpha(opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                paint(children)
                context.endTransparencyLayer()
            case .blurred(_, let children):
                paint(children) // drawn sharp: this reference has no blur
            case .clipped(let rect, let children):
                context.clip(to: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
                paint(children)
            case .image(let image):
                context.setAlpha(image.opacity)
                context.concatenate(image.transform.cgAffine)
                context.translateBy(x: image.rect.minX, y: image.rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image.image, in: CGRect(x: 0, y: 0, width: image.rect.width, height: image.rect.height))
            }
            context.restoreGState()
        }
    }
    paint(list.nodes)
    return try #require(context.makeImage())
}

private func cgGradient(_ ramp: Gradient, space: CGColorSpace) -> CGGradient? {
    let components = ramp.stops.flatMap { [$0.color.red, $0.color.green, $0.color.blue, $0.color.alpha].map { CGFloat($0) } }
    let locations = ramp.stops.map { CGFloat($0.offset) }
    return CGGradient(colorSpace: space, colorComponents: components, locations: locations, count: locations.count)
}

extension VectorArtifacts {
    @Test func repeatedOutlinesMatchTheIndependentlyStrokedPicture() throws {
        let doc = TextDocument(text: "OgO\ngOg", style: TextStyle(fontName: "HelveticaNeue", fontSize: 72), justification: .center)
        for (start, end, em) in [(0.0, 37.0, 0.02), (21, 91, 0.04), (0, 100, 0.14)] {
            let pair = outlinePictures(doc, start: start, end: end, em: em, ink: .white)
            #expect(pair.actual.count == pair.reference.count)
            let offset = Vec2(167.25, 89.5)
            let a = try #require(rasterize(DrawList(nodes: moved(pair.actual, by: offset))).dataProvider?.data) as Data
            let b = try #require(rasterize(DrawList(nodes: moved(pair.reference, by: offset))).dataProvider?.data) as Data
            let largestChange = zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(largestChange == 0, "Outline \(start)–\(end), \(em) em")
        }

        let paragraph = TextDocument(text: String(repeating: "OgOggOgO\n", count: 7),
                                     style: TextStyle(fontName: "HelveticaNeue", fontSize: 34))
        let parallel = outlinePictures(paragraph, start: 19, end: 71, em: 0.033, ink: .white)
        #expect(parallel.actual.count == 56)
        #expect(parallel.actual == parallel.reference)
    }

    @Test func roundFiveEngineGapPictures() throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let blue = RGBAColor(red: 0.43, green: 0.79, blue: 1)
        let amber = RGBAColor(red: 1, green: 0.64, blue: 0.31)
        let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 45)

        func draw(_ document: TextDocument, _ values: [String: PropertyValue] = [:]) -> [DrawNode] {
            VectorContents.drawList(text: SampledText(document: document, animators: [SampledTextAnimator(selectors: [], values: values)])).nodes
        }
        func picture(_ name: String, _ nodes: [DrawNode]) throws {
            try render(DrawList(nodes: nodes), to: url.appendingPathComponent("s4-\(name).png"))
        }
        func bar(_ rect: Rect) -> DrawNode {
            .fill(DrawFill(path: .rectangle(rect), paint: .solid(blue), opacity: 0.35))
        }

        let words = TextDocument(text: "Dawn, — pre-dawn", style: style)
        let wordFrames = [32.0, 65, 100].enumerated().flatMap { frame, revealed in
            let tail = SampledTextAnimator.Selector(unit: .words, shape: .square, randomizeOrder: false,
                                                    values: ["start": .number(revealed), "smoothness": .number(0)])
            let fade = SampledTextAnimator(selectors: [tail], values: ["opacity": .number(0)])
            return moved(VectorContents.drawList(text: SampledText(document: words, animators: [fade])).nodes,
                         by: Vec2(46, 68 + Double(frame) * 88))
        }
        try picture("words", wordFrames)

        let title = TextDocument(text: "Shore\nLow tide", style: TextStyle(fontName: style.fontName, fontSize: 34), justification: .center)
        let tracking = [0.0, 100, 200].enumerated().flatMap { frame, tracking in
            let x = Double(frame) * 206 + 114
            return [bar(Rect(x: x - 0.5, y: 50, width: 1, height: 178))]
                + moved(draw(title, ["tracking": .number(tracking)]), by: Vec2(x, 119))
        }
        try picture("tracking", tracking)

        let dropText = "Fog drifts\nÀ l’aube"
        let drop = TextDocument(text: dropText, style: style, runs: [
            TextStyleRun(location: 11, length: dropText.utf16.count - 11,
                         style: TextStyle(fontName: style.fontName, fontSize: style.fontSize, fillColor: amber)),
        ])
        let second = SampledTextAnimator.Selector(unit: .lines, shape: .square, randomizeOrder: false, values: ["start": .number(50)])
        var fall = SampledTextAnimator(selectors: [second], values: ["position": .vec2(Vec2(0, -24))])
        let unclipped = VectorContents.drawList(text: SampledText(document: drop, animators: [fall])).nodes
        fall.clipID = TextAnimatorClip.originalLine
        let clipped = VectorContents.drawList(text: SampledText(document: drop, animators: [fall])).nodes
        try picture("line-drop", moved(unclipped, by: Vec2(46, 139)) + moved(clipped, by: Vec2(350, 139)))

        let anchor = [80.0, 120].enumerated().flatMap { row, size in
            let h = TextDocument(text: "H", style: TextStyle(fontName: "Menlo-Regular", fontSize: size))
            guard let glyph = TextLayout(h).glyphs.first else { return [DrawNode]() }
            let pivot = Vec2(glyph.advance / (2 * size), -0.35)
            let rotated = draw(h, ["rotation": .number(180), "anchorPointEm": .vec2(pivot)])
            let y = Double(row) * 133 + 106
            let zero = Vec2(205, y), turn = Vec2(390, y)
            let mark = BezierPath.ellipse(in: Rect(x: pivot.x * size - 3, y: pivot.y * size - 3, width: 6, height: 6))
            let dot = DrawNode.fill(DrawFill(path: mark, paint: .solid(amber)))
            return moved(draw(h) + [dot], by: zero) + moved(rotated + [dot], by: turn)
        }
        try picture("em-anchor", anchor)

        let trace = TextDocument(text: "OggO OggO", style: TextStyle(fontName: style.fontName, fontSize: 66))
        let tracePair = outlinePictures(trace, start: 19, end: 71, em: 0.033, ink: blue)
        let offset = Vec2(65, 96)
        try picture("outline", moved(tracePair.reference, by: offset) + moved(tracePair.actual, by: offset + Vec2(0, 117)))

        let opacityText = TextDocument(text: "HO", style: TextStyle(fontName: style.fontName, fontSize: 108, fillColor: amber))
        let fade = SampledTextAnimator(selectors: [], values: ["opacity": .number(50)])
        var paint = SampledText(document: opacityText, animators: [fade])
        paint.outline = ["widthEm": .number(0.085), "color": .color(blue)]
        let isolated = VectorContents.drawList(text: paint).nodes
        paint.outline?["fillOpacity"] = .number(0)
        let hollow = VectorContents.drawList(text: paint).nodes
        try picture("opacity", moved(isolated, by: Vec2(142, 184)) + moved(hollow, by: Vec2(367, 184)))
    }

    @Test func renderRoundFiveTextPrimitives() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["PHASMA_PICTURE_DIR"] ?? environment["PHASMA_VECTOR_PNG_DIR"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let paper = RGBAColor(red: 0.93, green: 0.96, blue: 1)
        let sky = RGBAColor(red: 0.42, green: 0.82, blue: 1)
        let coral = RGBAColor(red: 1, green: 0.6, blue: 0.39)

        func sequence(_ unit: TextSelectorUnit, progress: Double) -> SampledTextAnimator.Selector {
            var selector = SampledTextAnimator.Selector(unit: unit, shape: .square, randomizeOrder: false, values: [:])
            selector.kindID = TextSelectorKind.sequence
            selector.progress = progress
            return selector
        }

        let riseStyle = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 74, fillColor: paper, leading: 100)
        let twoLines = TextDocument(text: "À la lumière\nAbove the fog", style: riseStyle)
        var rise = SampledTextAnimator(selectors: [sequence(.lines, progress: 0.80)], values: ["positionEm": .vec2(Vec2(0, 0.85))])
        rise.groupingID = TextAnimatorGrouping.line
        rise.clipID = TextAnimatorClip.originalLine
        let risen = VectorContents.drawList(text: SampledText(document: twoLines, animators: [rise]))
        try render(DrawList(nodes: moved(risen.nodes, by: Vec2(66, 102))), to: url.appendingPathComponent("s1-line-rise.png"))

        let hingeStyle = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72, fillColor: sky)
        let hingeTitle = TextDocument(text: "Fold the light", style: hingeStyle, runs: [
            TextStyleRun(location: 5, length: 3, style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72, fillColor: coral)),
        ])
        var hinge = SampledTextAnimator(selectors: [sequence(.words, progress: 0.45)],
                                       values: ["rotation": .number(-28), "positionEm": .vec2(Vec2(0, 0.22))])
        hinge.groupingID = TextAnimatorGrouping.word
        let rotated = VectorContents.drawList(text: SampledText(document: hingeTitle, animators: [hinge]))
        try render(DrawList(nodes: moved(rotated.nodes, by: Vec2(90, 183))), to: url.appendingPathComponent("s1-word-hinge.png"))

        let accentStyle = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 120, fillColor: sky, tracking: 40)
        var trace = SampledText(document: TextDocument(text: "ORBIT", style: accentStyle))
        trace.outline = ["end": .number(50), "widthEm": .number(0.036), "color": .color(sky), "fillOpacity": .number(12)]
        let outlined = VectorContents.drawList(text: trace)
        try render(DrawList(nodes: moved(outlined.nodes, by: Vec2(110, 192))), to: url.appendingPathComponent("s1-outline-half.png"))
    }
}

private func outlinePictures(_ doc: TextDocument, start: Double, end: Double, em: Double,
                             ink: RGBAColor) -> (actual: [DrawNode], reference: [DrawNode]) {
    var text = SampledText(document: doc)
    text.outline = ["start": .number(start), "end": .number(end), "widthEm": .number(em),
                    "fillOpacity": .number(0), "color": .color(ink)]
    let reference = TextLayout(doc).glyphs.filter { !$0.outline.isEmpty }.map { glyph in
        let trimmed = TextContourGeometry.trimmedContours(glyph.outline, start: start / 100, end: end / 100)
        let path = trimmed.stroked(width: em * glyph.style.fontSize, cap: .round, join: .round)
        return DrawNode.fill(DrawFill(path: path, paint: .solid(ink)))
    }
    return (VectorContents.drawList(text: text).nodes, reference)
}
