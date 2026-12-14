// OWNER: Viewer workstream. Draws an `OverlayScene` into a y-down Core Graphics context in view points.
// The same code draws the live overlay view and the offscreen snapshots. Marks keep their size in
// points at every zoom; every mark sits on a dark halo so it reads on light and dark pictures; straight
// lines are placed on device pixels so they stay sharp at 1× and 2×.
import AppKit
import PhasmaCore
import simd

enum OverlayRenderer {
    typealias V = Theme.Viewer

    static func draw(_ scene: OverlayScene, in ctx: CGContext, bounds: CGRect) {
        let m = scene.mapping
        let s = max(scene.backingScale, 1)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineJoin(.miter)
        ctx.setLineCap(.butt)

        let picture = CGRect(origin: m.origin, size: CGSize(width: CGFloat(scene.compositionSize.width) * m.scale,
                                                             height: CGFloat(scene.compositionSize.height) * m.scale))
        if let grid = scene.grid { drawGrid(grid, picture: picture, scene: scene, ctx: ctx) }
        if scene.pixelGrid { drawPixelGrid(picture: picture, bounds: bounds, scene: scene, ctx: ctx) }

        // The frame outline: where the composition ends when the stage colour is close to the picture.
        stroke(ctx, CGPath(rect: crispRect(picture, s), transform: nil), color: V.frameOutline, width: 1, halo: false)

        for outline in scene.nulls { strokePolygon(outline.map(m.view), ctx: ctx, color: V.nullOutline, scale: s) }

        for drawn in scene.paths { drawPath(drawn, scene: scene, ctx: ctx) }
        for path in scene.motionPaths { drawMotionPath(path, selected: scene.selectedKeys, mapping: m, ctx: ctx, scale: s) }
        drawBoxes(scene.boxes, mapping: m, ctx: ctx, scale: s)
        for point in scene.effectPoints { drawEffectPoint(m.view(point), ctx: ctx) }
        if let corners = scene.freeTransform { drawFreeTransform(corners.map(m.view), ctx: ctx, scale: s) }
        if let outline = scene.pickLayer {
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            strokePolygon(outline.map(m.view), ctx: ctx, color: V.penDraft, scale: s)
            ctx.restoreGState()
        }
        if let outline = scene.draftOutline {
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            stroke(ctx, bezier(outline, mapping: m), color: V.penDraft)
            ctx.restoreGState()
        }
        if let pen = scene.penPath { drawPen(pen, mapping: m, ctx: ctx, scale: s) }
        if let text = scene.text { drawText(text, mapping: m, ctx: ctx, scale: s) }
        drawTracking(scene, mapping: m, ctx: ctx, scale: s)

        drawGuides(scene, bounds: bounds, ctx: ctx)
        for line in scene.snapLines { drawSnapLine(line, mapping: m, bounds: bounds, ctx: ctx, scale: s) }
        if let marquee = scene.marquee {
            let a = m.view(Vec2(marquee.minX, marquee.minY)), b = m.view(Vec2(marquee.maxX, marquee.maxY))
            let r = crispRect(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), s)
            ctx.setFillColor(V.marqueeFill)
            ctx.fill(r)
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            stroke(ctx, CGPath(rect: r, transform: nil), color: V.marqueeEdge, width: 1)
            ctx.restoreGState()
        }
    }

    // MARK: Pixel alignment

    /// A coordinate for a line of `width` points: centred on a device pixel for odd device widths,
    /// on a pixel boundary for even ones.
    static func crisp(_ v: CGFloat, _ scale: CGFloat, width: CGFloat = 1) -> CGFloat {
        let device = (width * scale).rounded()
        return Int(device) % 2 == 1 ? ((v * scale).rounded(.down) + 0.5) / scale : (v * scale).rounded() / scale
    }

    static func crispRect(_ r: CGRect, _ scale: CGFloat) -> CGRect {
        let x0 = crisp(r.minX, scale), y0 = crisp(r.minY, scale), x1 = crisp(r.maxX, scale), y1 = crisp(r.maxY, scale)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// A small square centred on `p`, its edges on device pixels.
    static func handleRect(_ p: CGPoint, size: CGFloat, scale: CGFloat) -> CGRect {
        let half = size / 2
        let x = ((p.x - half) * scale).rounded() / scale, y = ((p.y - half) * scale).rounded() / scale
        return CGRect(x: x, y: y, width: size, height: size)
    }

    // MARK: Primitives

    static func stroke(_ ctx: CGContext, _ path: CGPath, color: CGColor, width: CGFloat = V.line, halo: Bool = true) {
        if halo {
            ctx.addPath(path)
            ctx.setStrokeColor(V.haloColor)
            ctx.setLineWidth(width + V.halo - 1)
            ctx.strokePath()
        }
        ctx.addPath(path)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    static func strokePolygon(_ points: [CGPoint], ctx: CGContext, color: CGColor, scale: CGFloat, closed: Bool = true) {
        guard points.count > 1 else { return }
        let path = CGMutablePath()
        path.addLines(between: points)
        if closed { path.closeSubpath() }
        stroke(ctx, path, color: color)
    }

    /// A filled square handle with a contrasting edge.
    static func fillHandle(_ p: CGPoint, size: CGFloat, fill: CGColor, ctx: CGContext, scale: CGFloat, round: Bool = false) {
        let r = handleRect(p, size: size, scale: scale)
        let path = round ? CGPath(ellipseIn: r, transform: nil) : CGPath(rect: r, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(fill)
        ctx.fillPath()
        ctx.addPath(round ? CGPath(ellipseIn: r.insetBy(dx: -0.5, dy: -0.5), transform: nil) : CGPath(rect: r.insetBy(dx: -0.5, dy: -0.5), transform: nil))
        ctx.setStrokeColor(V.handleEdge)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    /// A hollow square with a halo inside and out.
    static func hollowHandle(_ p: CGPoint, size: CGFloat, color: CGColor, ctx: CGContext, scale: CGFloat) {
        let r = handleRect(p, size: size, scale: scale).insetBy(dx: 0.5, dy: 0.5)
        stroke(ctx, CGPath(rect: r, transform: nil), color: color)
    }

    static func bezier(_ path: BezierPath, mapping m: ViewMapping) -> CGPath {
        var t = m.transform.cg
        return path.cgPath.copy(using: &t) ?? path.cgPath
    }

    // MARK: Layers

    /// Every selected layer's box, handles and anchor, batched by label colour (one stroke or fill
    /// per kind of mark, not per layer: fifty selected layers draw as quickly as a few).
    static func drawBoxes(_ boxes: [OverlayScene.LayerBox], mapping m: ViewMapping, ctx: CGContext, scale: CGFloat) {
        guard !boxes.isEmpty else { return }
        var byLabel: [LabelColor: (outlines: CGMutablePath, handles: [CGRect])] = [:]
        let anchors = CGMutablePath()
        for box in boxes {
            let corners = box.corners.map(m.view)
            guard corners.count >= 3 else { continue }
            var entry = byLabel[box.label] ?? (CGMutablePath(), [])
            let axisAligned = corners.count == 4 && abs(corners[0].y - corners[1].y) < 0.01 && abs(corners[0].x - corners[3].x) < 0.01
                && abs(corners[1].x - corners[2].x) < 0.01 && abs(corners[2].y - corners[3].y) < 0.01
            if axisAligned {
                let r = CGRect(x: min(corners[0].x, corners[2].x), y: min(corners[0].y, corners[2].y),
                               width: abs(corners[2].x - corners[0].x), height: abs(corners[2].y - corners[0].y))
                entry.outlines.addRect(crispRect(r, scale))
            } else {
                entry.outlines.addLines(between: corners)
                entry.outlines.closeSubpath()
            }
            if box.showsHandles {
                for corner in box.cornerHandles { entry.handles.append(handleRect(m.view(corner), size: V.handleSize, scale: scale)) }
                // Edge handles only where the edge is long enough to tell them from the corners.
                for edge in box.edgeHandles where m.view(edge.from).distance(to: m.view(edge.to)) >= V.handleSize * 3 {
                    entry.handles.append(handleRect(m.view(edge.point), size: V.handleSize, scale: scale))
                }
            }
            byLabel[box.label] = entry
            addAnchor(m.view(box.anchor), to: anchors, scale: scale)
        }
        for (label, entry) in byLabel { stroke(ctx, entry.outlines, color: V.data(label)) }
        // Handles: a contrasting edge one point wider, then the fill — pixel-aligned rectangles.
        ctx.saveGState()
        ctx.setShouldAntialias(false)
        let edge = 1 / scale
        ctx.setFillColor(V.handleEdge)
        ctx.fill(byLabel.values.flatMap { $0.handles.map { $0.insetBy(dx: -edge, dy: -edge) } })
        for (label, entry) in byLabel {
            ctx.setFillColor(V.data(label))
            ctx.fill(entry.handles.map { $0.insetBy(dx: edge, dy: edge) })
        }
        ctx.restoreGState()
        stroke(ctx, anchors, color: V.anchor)
    }

    static func addAnchor(_ p: CGPoint, to path: CGMutablePath, scale: CGFloat) {
        let c = CGPoint(x: crisp(p.x, scale), y: crisp(p.y, scale))
        let r = V.anchorRadius, l = V.anchorCross
        path.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        path.move(to: CGPoint(x: c.x - l, y: c.y)); path.addLine(to: CGPoint(x: c.x - r, y: c.y))
        path.move(to: CGPoint(x: c.x + r, y: c.y)); path.addLine(to: CGPoint(x: c.x + l, y: c.y))
        path.move(to: CGPoint(x: c.x, y: c.y - l)); path.addLine(to: CGPoint(x: c.x, y: c.y - r))
        path.move(to: CGPoint(x: c.x, y: c.y + r)); path.addLine(to: CGPoint(x: c.x, y: c.y + l))
    }

    static func drawAnchor(_ p: CGPoint, ctx: CGContext, scale: CGFloat) {
        let path = CGMutablePath()
        addAnchor(p, to: path, scale: scale)
        stroke(ctx, path, color: V.anchor)
    }

    // MARK: Paths

    static func drawPath(_ drawn: OverlayScene.DrawnPath, scene: OverlayScene, ctx: CGContext) {
        let m = scene.mapping, s = max(scene.backingScale, 1)
        let color = V.data(drawn.label)
        stroke(ctx, bezier(drawn.path, mapping: m), color: color)
        guard !drawn.isLocked else { return }
        for (c, contour) in drawn.path.contours.enumerated() {
            for (v, vertex) in contour.vertices.enumerated() {
                let p = m.view(vertex.point)
                if drawn.selected.contains(.init(contour: c, vertex: v)) {
                    for tangent in [vertex.inTangent, vertex.outTangent] where simd_length(tangent) > 1e-9 {
                        let end = m.view(vertex.point + tangent)
                        let line = CGMutablePath()
                        line.move(to: p); line.addLine(to: end)
                        stroke(ctx, line, color: color)
                        fillHandle(end, size: V.tangentDot, fill: color, ctx: ctx, scale: s, round: true)
                    }
                    fillHandle(p, size: V.vertexSize, fill: color, ctx: ctx, scale: s)
                } else {
                    hollowHandle(p, size: V.vertexSize, color: color, ctx: ctx, scale: s)
                }
            }
        }
    }

    static func drawPen(_ path: BezierPath, mapping m: ViewMapping, ctx: CGContext, scale s: CGFloat) {
        stroke(ctx, bezier(path, mapping: m), color: V.penDraft)
        for contour in path.contours {
            for (i, vertex) in contour.vertices.enumerated() {
                let p = m.view(vertex.point)
                for tangent in [vertex.inTangent, vertex.outTangent] where simd_length(tangent) > 1e-9 {
                    let line = CGMutablePath()
                    line.move(to: p); line.addLine(to: m.view(vertex.point + tangent))
                    stroke(ctx, line, color: V.penDraft)
                    fillHandle(m.view(vertex.point + tangent), size: V.tangentDot, fill: V.penDraft, ctx: ctx, scale: s, round: true)
                }
                if i == 0 { hollowHandle(p, size: V.vertexSize + 2, color: V.penDraft, ctx: ctx, scale: s) }
                fillHandle(p, size: V.vertexSize, fill: V.penDraft, ctx: ctx, scale: s)
            }
        }
    }

    // MARK: Motion paths

    static func drawMotionPath(_ path: MotionPath, selected: Set<UUID>, mapping m: ViewMapping, ctx: CGContext, scale: CGFloat) {
        let color = V.data(path.label)
        let points = path.dots.map(m.view)
        if points.count > 1 {
            let line = CGMutablePath()
            line.addLines(between: points)
            stroke(ctx, line, color: color)
        }
        // A dot per frame: their spacing shows speed.
        let r = V.motionDot / 2
        let halo = CGMutablePath(), dots = CGMutablePath()
        for p in points {
            halo.addEllipse(in: CGRect(x: p.x - r - 0.75, y: p.y - r - 0.75, width: (r + 0.75) * 2, height: (r + 0.75) * 2))
            dots.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        ctx.addPath(halo)
        ctx.setFillColor(V.haloColor)
        ctx.fillPath()
        ctx.addPath(dots)
        ctx.setFillColor(color)
        ctx.fillPath()
        for key in path.keys {
            let p = m.view(key.point)
            for end in [key.inHandle, key.outHandle].compactMap({ $0 }) {
                let e = m.view(end)
                let line = CGMutablePath()
                line.move(to: p); line.addLine(to: e)
                stroke(ctx, line, color: color)
                fillHandle(e, size: V.tangentDot, fill: color, ctx: ctx, scale: scale, round: true)
            }
            if selected.contains(key.id) { fillHandle(p, size: V.keySize, fill: color, ctx: ctx, scale: scale) }
            else { hollowHandle(p, size: V.keySize, color: color, ctx: ctx, scale: scale) }
        }
    }

    // MARK: Text

    static func drawText(_ text: OverlayScene.TextOverlay, mapping m: ViewMapping, ctx: CGContext, scale: CGFloat) {
        // Every mark goes through the layer's projection: a rotated, scaled, parented or camera-viewed
        // text layer shows its box, selection and caret where its glyphs are drawn.
        func view(_ p: Vec2) -> CGPoint? { text.point(p).map(m.view) }
        func quad(_ r: Rect) -> CGPath? {
            let corners = r.corners.compactMap(view)
            guard corners.count == 4 else { return nil }
            let path = CGMutablePath()
            path.addLines(between: corners)
            path.closeSubpath()
            return path
        }
        if let box = text.box {
            if let outline = quad(box) {
                ctx.saveGState()
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                stroke(ctx, outline, color: V.penDraft)
                ctx.restoreGState()
            }
            // The box's resize handles: its corners and the middles of its edges.
            for point in TextBoxHandle.allCases.compactMap({ view($0.point(in: box)) }) {
                hollowHandle(point, size: V.handleSize, color: V.penDraft, ctx: ctx, scale: scale)
            }
        }
        if !text.selection.isEmpty {
            ctx.setFillColor(V.textSelection)
            for q in text.selection {
                let points = q.compactMap(view)
                guard points.count == 4 else { continue }
                ctx.addLines(between: points)
                ctx.closePath()
            }
            ctx.fillPath()
        }
        // Marked text (an input method's composition): underlined along each quad's bottom edge.
        let underline = CGMutablePath()
        for q in text.marked where q.count == 4 {
            guard let a = view(q[3]), let b = view(q[2]) else { continue }
            underline.move(to: a); underline.addLine(to: b)
        }
        if !underline.isEmpty { stroke(ctx, underline, color: V.caret, width: 1.5) }
        if let caret = text.caret, caret.count == 2, text.caretVisible, let top = view(caret[0]), let bottom = view(caret[1]) {
            let line = CGMutablePath()
            let x = abs(top.x - bottom.x) < 0.01 ? crisp(top.x, scale, width: V.caretWidth) : top.x
            line.move(to: CGPoint(x: x, y: top.y)); line.addLine(to: CGPoint(x: abs(top.x - bottom.x) < 0.01 ? x : bottom.x, y: bottom.y))
            stroke(ctx, line, color: V.caret, width: V.caretWidth)
        }
    }

    // MARK: Tracker

    static func drawTracking(_ scene: OverlayScene, mapping m: ViewMapping, ctx: CGContext, scale: CGFloat) {
        if scene.trackPath.count >= 2 {
            strokePolygon(scene.trackPath.map(m.view), ctx: ctx, color: V.trackPath, scale: scale, closed: false)
            for point in scene.trackPath { fillHandle(m.view(point), size: V.motionDot * 2, fill: V.trackPath, ctx: ctx, scale: scale, round: true) }
        }
        if let point = scene.trackPoint {
            // The point at the playhead: a ring with a cross, so it reads as "here" on any picture.
            let p = m.view(point)
            let ring = CGMutablePath()
            ring.addEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
            ring.move(to: CGPoint(x: p.x - 9, y: p.y)); ring.addLine(to: CGPoint(x: p.x + 9, y: p.y))
            ring.move(to: CGPoint(x: p.x, y: p.y - 9)); ring.addLine(to: CGPoint(x: p.x, y: p.y + 9))
            stroke(ctx, ring, color: V.trackRegion, width: 1.5)
        }
        if let region = scene.trackRegion, region.outline.count >= 3 {
            strokePolygon(region.outline.map(m.view), ctx: ctx, color: V.trackRegion, scale: scale)
            for handle in region.handles { hollowHandle(m.view(handle), size: V.handleSize, color: V.trackRegion, ctx: ctx, scale: scale) }
        }
    }

    // MARK: Other marks

    static func drawEffectPoint(_ p: CGPoint, ctx: CGContext) {
        let r: CGFloat = 6
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        path.move(to: CGPoint(x: p.x - r - 4, y: p.y)); path.addLine(to: CGPoint(x: p.x + r + 4, y: p.y))
        path.move(to: CGPoint(x: p.x, y: p.y - r - 4)); path.addLine(to: CGPoint(x: p.x, y: p.y + r + 4))
        stroke(ctx, path, color: V.effectPoint)
    }

    static func drawFreeTransform(_ corners: [CGPoint], ctx: CGContext, scale: CGFloat) {
        strokePolygon(corners, ctx: ctx, color: V.penDraft, scale: scale)
        for i in 0..<corners.count {
            fillHandle(corners[i], size: V.handleSize, fill: V.penDraft, ctx: ctx, scale: scale)
            let mid = CGPoint(x: (corners[i].x + corners[(i + 1) % 4].x) / 2, y: (corners[i].y + corners[(i + 1) % 4].y) / 2)
            fillHandle(mid, size: V.handleSize, fill: V.penDraft, ctx: ctx, scale: scale)
        }
    }

    static func drawSnapLine(_ line: SnapLine, mapping m: ViewMapping, bounds: CGRect, ctx: CGContext, scale: CGFloat) {
        let path = CGMutablePath()
        switch line.axis {
        case .vertical:
            let x = crisp(m.view(Vec2(line.position, 0)).x, scale)
            path.move(to: CGPoint(x: x, y: m.view(Vec2(0, line.from)).y)); path.addLine(to: CGPoint(x: x, y: m.view(Vec2(0, line.to)).y))
        case .horizontal:
            let y = crisp(m.view(Vec2(0, line.position)).y, scale)
            path.move(to: CGPoint(x: m.view(Vec2(line.from, 0)).x, y: y)); path.addLine(to: CGPoint(x: m.view(Vec2(line.to, 0)).x, y: y))
        }
        stroke(ctx, path, color: V.snapLine)
    }

    static func drawGuides(_ scene: OverlayScene, bounds: CGRect, ctx: CGContext) {
        guard !scene.guides.isEmpty else { return }
        let m = scene.mapping, s = max(scene.backingScale, 1)
        let path = CGMutablePath()
        for guide in scene.guides {
            switch guide.axis {
            case .vertical:
                let x = crisp(m.view(Vec2(guide.position, 0)).x, s)
                path.move(to: CGPoint(x: x, y: bounds.minY)); path.addLine(to: CGPoint(x: x, y: bounds.maxY))
            case .horizontal:
                let y = crisp(m.view(Vec2(0, guide.position)).y, s)
                path.move(to: CGPoint(x: bounds.minX, y: y)); path.addLine(to: CGPoint(x: bounds.maxX, y: y))
            }
        }
        ctx.addPath(path)
        ctx.setStrokeColor(scene.guidesLocked ? V.guideLocked : V.guide)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    /// The proportional grid: one-device-pixel lines filled as rectangles (no antialiasing needed:
    /// they sit on device pixels), minor lines only when they are at least 6 points apart.
    static func drawGrid(_ grid: (spacing: Double, subdivisions: Int), picture: CGRect, scene: OverlayScene, ctx: CGContext) {
        let m = scene.mapping, s = max(scene.backingScale, 1)
        let major = grid.spacing
        let minor = major / Double(max(grid.subdivisions, 1))
        guard major > 0, CGFloat(major) * m.scale >= 4 else { return }
        let w = Double(scene.compositionSize.width), h = Double(scene.compositionSize.height)
        let line = 1 / s
        var minorRects: [CGRect] = [], majorRects: [CGRect] = []
        let showsMinor = CGFloat(minor) * m.scale >= 6
        let step = showsMinor ? minor : major
        func snap(_ v: CGFloat) -> CGFloat { (v * s).rounded(.down) / s }
        var i = 0
        var x = 0.0
        while x <= w + 1e-6 {
            let isMajor = abs((x / major).rounded() * major - x) < 1e-6
            let r = CGRect(x: snap(m.view(Vec2(x, 0)).x), y: picture.minY, width: line, height: picture.height)
            if isMajor { majorRects.append(r) } else { minorRects.append(r) }
            i += 1
            x = Double(i) * step
        }
        i = 0
        var y = 0.0
        while y <= h + 1e-6 {
            let isMajor = abs((y / major).rounded() * major - y) < 1e-6
            let r = CGRect(x: picture.minX, y: snap(m.view(Vec2(0, y)).y), width: picture.width, height: line)
            if isMajor { majorRects.append(r) } else { minorRects.append(r) }
            i += 1
            y = Double(i) * step
        }
        ctx.saveGState()
        ctx.setShouldAntialias(false)
        ctx.setFillColor(V.grid)
        ctx.fill(minorRects)
        ctx.setFillColor(V.gridMajor)
        ctx.fill(majorRects)
        ctx.restoreGState()
    }

    /// One device-pixel lines between composition pixels, only where they are visible.
    static func drawPixelGrid(picture: CGRect, bounds: CGRect, scene: OverlayScene, ctx: CGContext) {
        let m = scene.mapping, s = max(scene.backingScale, 1)
        let visible = picture.intersection(bounds)
        guard !visible.isNull, m.scale > 0 else { return }
        let a = m.composition(visible.origin), b = m.composition(CGPoint(x: visible.maxX, y: visible.maxY))
        let path = CGMutablePath()
        for x in Int(a.x.rounded(.down))...Int(b.x.rounded(.up)) {
            let vx = (m.view(Vec2(Double(x), 0)).x * s).rounded() / s
            path.move(to: CGPoint(x: vx, y: visible.minY)); path.addLine(to: CGPoint(x: vx, y: visible.maxY))
        }
        for y in Int(a.y.rounded(.down))...Int(b.y.rounded(.up)) {
            let vy = (m.view(Vec2(0, Double(y))).y * s).rounded() / s
            path.move(to: CGPoint(x: visible.minX, y: vy)); path.addLine(to: CGPoint(x: visible.maxX, y: vy))
        }
        ctx.addPath(path)
        ctx.setStrokeColor(V.pixelGrid)
        ctx.setLineWidth(1 / s)
        ctx.strokePath()
    }
}
