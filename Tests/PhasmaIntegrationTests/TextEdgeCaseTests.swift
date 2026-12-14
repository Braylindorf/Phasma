import CoreGraphics
import CoreVideo
import Foundation
import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaRender
import PhasmaTestSupport
import PhasmaVector
import Testing

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

private struct DrawnGlyph {
    let bounds: Rect
    let opacity: Double
    let isImage: Bool
    var centerX: Double { bounds.x + bounds.width / 2 }
}

/// Flattens a DrawList into leaf glyph records (fills and color-glyph images) with accumulated opacity.
private func drawnGlyphs(in list: DrawList) -> [DrawnGlyph] {
    var result: [DrawnGlyph] = []
    func visit(_ nodes: [DrawNode], opacity: Double) {
        for node in nodes {
            switch node {
            case .fill(let fill):
                let alpha = fill.opacity * opacity
                if alpha > 0, !fill.path.isEmpty {
                    result.append(DrawnGlyph(bounds: fill.path.bounds, opacity: alpha, isImage: false))
                }
            case .image(let image):
                let alpha = image.opacity * opacity
                if alpha > 0 {
                    result.append(DrawnGlyph(bounds: image.transform.boundingBox(of: image.rect), opacity: alpha, isImage: true))
                }
            case .group(let groupOpacity, _, let children):
                visit(children, opacity: opacity * groupOpacity)
            case .blurred(_, let children), .clipped(_, let children):
                visit(children, opacity: opacity)
            }
        }
    }
    visit(list.nodes, opacity: 1)
    return result
}

private func unionBounds(_ glyphs: [DrawnGlyph]) -> Rect {
    guard let first = glyphs.first else { return .zero }
    return glyphs.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
}

private func close(_ a: Double, _ b: Double, tolerance: Double = 1e-3) -> Bool {
    abs(a - b) <= tolerance
}

private func closeRect(_ a: Rect, _ b: Rect, tolerance: Double = 1e-2) -> Bool {
    close(a.x, b.x, tolerance: tolerance)
        && close(a.y, b.y, tolerance: tolerance)
        && close(a.width, b.width, tolerance: tolerance)
        && close(a.height, b.height, tolerance: tolerance)
}

/// Evaluates a composition at `time` and returns the sole active text layer's vector content and diagnostics.
private func evaluateText(in project: Project, compID: UUID, layerID: UUID? = nil, at time: MediaTime) throws -> (content: VectorContent, list: DrawList, diagnostics: [PlanDiagnostic]) {
    let evaluator = Evaluator(project: project)
    let plan = try #require(evaluator.plan(compID, RenderRequest(time: time, scale: 1)))
    let plannedLayer: PlannedLayer
    if let layerID {
        plannedLayer = try #require(plan.layers.first(where: { $0.layerID == layerID }), "Expected layer \(layerID) to be active at \(time.seconds)s")
    } else {
        plannedLayer = try #require(plan.layers.first, "Expected an active text layer at \(time.seconds)s")
    }
    let sample = try #require(plannedLayer.samples.first)
    guard case .vector(let content) = sample.content else {
        Issue.record("Expected vector content for text layer")
        throw PhasmaError("Expected vector content.")
    }
    return (content, content.drawList(), plan.diagnostics)
}

private func makeTextProject(document: TextDocument, animators: [TextAnimator] = [], frameRate: FrameRate = .fps30,
                             duration: MediaTime = MediaTime(seconds: 4), startTime: MediaTime = .zero,
                             inPoint: MediaTime? = nil, outPoint: MediaTime? = nil,
                             size: PixelSize = PixelSize(width: 960, height: 540)) -> (project: Project, compID: UUID, layerID: UUID) {
    var comp = Composition(name: "EdgeCase", size: size, frameRate: frameRate, duration: duration)
    var layer = Layer.text(document, name: "Title", position: Vec2(Double(size.width) / 2, Double(size.height) / 2), in: comp)
    layer.startTime = startTime
    layer.inPoint = inPoint ?? .zero
    layer.outPoint = outPoint ?? duration
    if case .text(var data) = layer.source {
        data.animators = animators
        layer.source = .text(data)
    }
    comp.layers = [layer]
    var project = Project(name: "TextEdgeCases")
    project.compositions = [comp]
    return (project, comp.id, layer.id)
}

private func manualSequenceAnimator(progress: Double, spread: Double = 100, unit: TextSelectorUnit = .characters,
                                    orderID: String = TextSequenceOrder.forward, responseID: String = TextSequenceResponse.linear,
                                    polarityID: String = TextSequencePolarity.reveal,
                                    properties: [String: AnimatedProperty]) -> TextAnimator {
    let timing = TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: seconds(1))
    let selector = TextRangeSelector.sequence(
        unit: unit, timing: timing, orderID: orderID, responseID: responseID, polarityID: polarityID,
        properties: [
            "progress": .number(progress),
            "spread": .number(spread),
            "amount": .number(100),
        ]
    )
    return TextAnimator(name: "Seq", selectors: [selector], properties: properties)
}

private func bgraBytes(of frame: VideoFrame) throws -> Data {
    let buffer = try ContractSupport.bgra(frame)
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer))
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    var data = Data(capacity: frame.size.height * frame.size.width * 4)
    for row in 0..<frame.size.height {
        data.append(base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: frame.size.width * 4)
    }
    return data
}

// MARK: - 1. Unicode semantics

@Suite struct TextEdgeCaseUnicodeTests {
    /// Rule: Extended grapheme clusters (including decomposed combining marks like e + U+0301 and
    /// non-precomposable clusters like x + U+0301) count as a single character unit and never split;
    /// every glyph in a cluster shares one weight, nothing draws at progress 0 for an opacity reveal,
    /// and everything rests at progress 1.
    @Test func combiningMarksNeverSplitAndCountAsOneCluster() throws {
        // Decomposed e + U+0301 (3 clusters: "a", "e\u{0301}", "b").
        let doc = TextDocument(text: "ae\u{0301}b", style: TextStyle(fontName: "HelveticaNeue", fontSize: 72))
        let plainProj = makeTextProject(document: doc)
        let plain = try evaluateText(in: plainProj.project, compID: plainProj.compID, at: .zero)
        let plainGlyphs = drawnGlyphs(in: plain.list)
        #expect(plainGlyphs.count >= 3)

        // Reveal with opacity 0 at hard steps (spread 100):
        // p = 0 -> 0 clusters visible; p = 25 (0.25*3=0.75) -> only "a";
        // p = 50 (0.50*3=1.5) -> "a" + "e\u{0301}"; p = 100 -> identical to plain.
        let p0Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 0, properties: ["opacity": .number(0)])])
        let p0 = try evaluateText(in: p0Proj.project, compID: p0Proj.compID, at: .zero)
        #expect(p0.diagnostics.isEmpty)
        #expect(drawnGlyphs(in: p0.list).isEmpty, "At progress 0 a reveal must draw nothing.")

        let p25Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 25, properties: ["opacity": .number(0)])])
        let p25 = try evaluateText(in: p25Proj.project, compID: p25Proj.compID, at: .zero)
        #expect(drawnGlyphs(in: p25.list).count == 1, "At progress 25% only the first cluster ('a') is revealed.")

        let p50Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 50, properties: ["opacity": .number(0)])])
        let p50 = try evaluateText(in: p50Proj.project, compID: p50Proj.compID, at: .zero)
        let p50Glyphs = drawnGlyphs(in: p50.list)
        #expect(p50Glyphs.count > 1 && p50Glyphs.count < plainGlyphs.count,
                "At progress 50% 'a' and all glyphs of 'e+acute' must be visible while 'b' remains hidden.")

        let p100Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 100, properties: ["opacity": .number(0)])])
        let p100 = try evaluateText(in: p100Proj.project, compID: p100Proj.compID, at: .zero)
        #expect(p100.list == plain.list, "At progress 100% the text must rest identically to plain text.")

        // Non-precomposable combining mark (x + U+0301): Core Text keeps 2 separate glyphs for one cluster.
        // Every glyph of the cluster must move together by the exact same displacement (never split).
        let multiGlyphDoc = TextDocument(text: "ax\u{0301}b", style: TextStyle(fontName: "HelveticaNeue", fontSize: 72))
        let multiPlainProj = makeTextProject(document: multiGlyphDoc)
        let multiPlain = try evaluateText(in: multiPlainProj.project, compID: multiPlainProj.compID, at: .zero)
        let multiPlainGlyphs = drawnGlyphs(in: multiPlain.list)
        #expect(multiPlainGlyphs.count >= 4, "Expected x + combining acute to produce base + mark glyphs.")

        let dy = 120.0
        let posProj = makeTextProject(document: multiGlyphDoc, animators: [
            manualSequenceAnimator(progress: 50, properties: ["position": .vec2(0, dy)]),
        ])
        let pos50 = try evaluateText(in: posProj.project, compID: posProj.compID, at: .zero)
        let pos50Glyphs = drawnGlyphs(in: pos50.list)
        #expect(pos50Glyphs.count == multiPlainGlyphs.count)
        // First cluster ("a") and every glyph of second cluster ("x\u{0301}") are at rest (delta y == 0);
        // only the last glyph ("b") is displaced by +dy.
        for i in 0..<(multiPlainGlyphs.count - 1) {
            #expect(close(pos50Glyphs[i].bounds.y - multiPlainGlyphs[i].bounds.y, 0),
                    "Glyph \(i) in 'a' or 'x+acute' split from its cluster at progress 50%.")
        }
        #expect(close(pos50Glyphs.last!.bounds.y - multiPlainGlyphs.last!.bounds.y, dy),
                "Final cluster 'b' should still be displaced by \(dy) at progress 50%.")
    }

    /// Rule: A ligature glyph covering several characters takes the mean of their combined weights.
    @Test func ligatureGlyphTakesMeanOfCoveredCharacterWeights() throws {
        let candidates = ["Georgia", "Baskerville", "HoeflerText-Regular", "TimesNewRomanPSMT", "HelveticaNeue"]
        let fontName = try #require(candidates.first { name in
            let layout = TextLayout(TextDocument(text: "fi", style: TextStyle(fontName: name, fontSize: 72)))
            return layout.glyphs.count == 1 && layout.glyphs[0].range == 0..<2
        }, "Expected at least one installed macOS font to form an 'fi' ligature.")

        let doc = TextDocument(text: "fi", style: TextStyle(fontName: fontName, fontSize: 72))
        let plainProj = makeTextProject(document: doc)
        let plain = try evaluateText(in: plainProj.project, compID: plainProj.compID, at: .zero)
        let plainGlyph = try #require(drawnGlyphs(in: plain.list).first)
        #expect(drawnGlyphs(in: plain.list).count == 1)

        // Reveal with opacity 0 at progress 0 draws nothing.
        let hiddenProj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 0, properties: ["opacity": .number(0)])])
        let hidden = try evaluateText(in: hiddenProj.project, compID: hiddenProj.compID, at: .zero)
        #expect(drawnGlyphs(in: hidden.list).isEmpty, "Ligature must not draw at progress 0 of an opacity reveal.")

        // Reveal with position (0, 100) at spread 100, progress 50%:
        // 'f' (rank 0): 0.5 * 2 = 1.0 > 0 -> u=1, weight=0; 'i' (rank 1): 1.0 > 1 false -> u=0, weight=1.
        // Mean weight across the two covered characters = 0.5 -> displacement = +50 px.
        let dy = 100.0
        let midProj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 50, properties: ["position": .vec2(0, dy)])])
        let mid = try evaluateText(in: midProj.project, compID: midProj.compID, at: .zero)
        let midGlyph = try #require(drawnGlyphs(in: mid.list).first)
        #expect(close(midGlyph.bounds.y - plainGlyph.bounds.y, dy * 0.5, tolerance: 0.25),
                "Ligature covering 2 characters with weights 0 and 1 must move by mean weight 0.5 (expected +50, got \(midGlyph.bounds.y - plainGlyph.bounds.y)).")

        // At progress 100%, both weights are 0 -> exact rest.
        let endProj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 100, properties: ["position": .vec2(0, dy)])])
        let end = try evaluateText(in: endProj.project, compID: endProj.compID, at: .zero)
        #expect(end.list == plain.list)
    }

    /// Rule: An emoji ZWJ sequence (family) is one extended grapheme cluster and never splits;
    /// nothing draws at progress 0 for a reveal, and everything rests at progress 1.
    @Test func emojiZWJFamilyIsOneClusterAndNeverSplits() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        let doc = TextDocument(text: "A\(family)B", style: TextStyle(fontName: "HelveticaNeue", fontSize: 72))
        let plainProj = makeTextProject(document: doc)
        let plain = try evaluateText(in: plainProj.project, compID: plainProj.compID, at: .zero)
        let plainGlyphs = drawnGlyphs(in: plain.list)
        let plainImages = plainGlyphs.filter(\.isImage)
        #expect(!plainImages.isEmpty, "Expected the ZWJ family emoji to produce a color glyph image.")

        let p0Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 0, properties: ["opacity": .number(0)])])
        let p0 = try evaluateText(in: p0Proj.project, compID: p0Proj.compID, at: .zero)
        #expect(p0.diagnostics.isEmpty)
        #expect(drawnGlyphs(in: p0.list).isEmpty, "At progress 0 nothing should draw.")

        // 3 clusters: "A" (0), family (1), "B" (2).
        // p = 25% -> 0.75 -> only "A" visible (zero emoji images).
        let p25Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 25, properties: ["opacity": .number(0)])])
        let p25Glyphs = drawnGlyphs(in: try evaluateText(in: p25Proj.project, compID: p25Proj.compID, at: .zero).list)
        #expect(p25Glyphs.count == 1 && !p25Glyphs[0].isImage, "At 25% only 'A' is revealed; the family emoji must remain hidden.")

        // p = 50% -> 1.5 -> "A" and the complete family emoji visible, "B" still hidden.
        let p50Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 50, properties: ["opacity": .number(0)])])
        let p50Glyphs = drawnGlyphs(in: try evaluateText(in: p50Proj.project, compID: p50Proj.compID, at: .zero).list)
        #expect(p50Glyphs.filter(\.isImage).count == plainImages.count, "At 50% the entire family emoji cluster must appear at once.")
        #expect(p50Glyphs.count == plainGlyphs.count - 1, "At 50% 'B' must remain hidden.")

        // p = 100% -> matches plain text.
        let p100Proj = makeTextProject(document: doc, animators: [manualSequenceAnimator(progress: 100, properties: ["opacity": .number(0)])])
        let p100 = try evaluateText(in: p100Proj.project, compID: p100Proj.compID, at: .zero)
        #expect(p100.list == plain.list)
    }

    /// Rule: A sequence's rank is logical (source) order, also for right-to-left text alone and mixed
    /// with Latin. For Hebrew, logical index 0 is the rightmost glyph visually.
    @Test func rightToLeftAndMixedBidiRankInLogicalOrder() throws {
        // Pure RTL: "שלום" (4 logical characters: ש=0 rightmost, ל=1, ו=2, ם=3 leftmost).
        let rtlDoc = TextDocument(text: "שלום", style: TextStyle(fontName: "HelveticaNeue", fontSize: 72))
        let rtlPlainProj = makeTextProject(document: rtlDoc)
        let rtlPlain = try evaluateText(in: rtlPlainProj.project, compID: rtlPlainProj.compID, at: .zero)
        let rtlPlainGlyphs = drawnGlyphs(in: rtlPlain.list)
        #expect(rtlPlainGlyphs.count == 4)
        let rightmostPlain = try #require(rtlPlainGlyphs.max(by: { $0.centerX < $1.centerX }))
        let leftmostPlain = try #require(rtlPlainGlyphs.min(by: { $0.centerX < $1.centerX }))
        #expect(rightmostPlain.centerX > leftmostPlain.centerX)

        // p = 0 -> empty.
        let rtl0Proj = makeTextProject(document: rtlDoc, animators: [manualSequenceAnimator(progress: 0, properties: ["opacity": .number(0)])])
        #expect(drawnGlyphs(in: try evaluateText(in: rtl0Proj.project, compID: rtl0Proj.compID, at: .zero).list).isEmpty)

        // p = 20% (0.20 * 4 = 0.8) -> only logical rank 0 ('ש'), which is visually rightmost.
        let rtl20Proj = makeTextProject(document: rtlDoc, animators: [manualSequenceAnimator(progress: 20, properties: ["opacity": .number(0)])])
        let rtl20Glyphs = drawnGlyphs(in: try evaluateText(in: rtl20Proj.project, compID: rtl20Proj.compID, at: .zero).list)
        #expect(rtl20Glyphs.count == 1)
        if let firstRevealed = rtl20Glyphs.first {
            #expect(closeRect(firstRevealed.bounds, rightmostPlain.bounds),
                    "First revealed RTL character must be logical index 0 (rightmost glyph), not leftmost.")
        }

        // p = 100% -> matches plain.
        let rtl100Proj = makeTextProject(document: rtlDoc, animators: [manualSequenceAnimator(progress: 100, properties: ["opacity": .number(0)])])
        #expect(try evaluateText(in: rtl100Proj.project, compID: rtl100Proj.compID, at: .zero).list == rtlPlain.list)

        // Mixed Latin + RTL: "AB של" (5 logical characters: A=0, B=1, ' '=2, ש=3, ל=4).
        let bidiDoc = TextDocument(text: "AB של", style: TextStyle(fontName: "HelveticaNeue", fontSize: 72))
        let bidiPlainProj = makeTextProject(document: bidiDoc)
        let bidiPlain = try evaluateText(in: bidiPlainProj.project, compID: bidiPlainProj.compID, at: .zero)
        let bidiPlainGlyphs = drawnGlyphs(in: bidiPlain.list)
        #expect(bidiPlainGlyphs.count == 4)
        let sortedByX = bidiPlainGlyphs.sorted { $0.centerX < $1.centerX }
        // Visual order left-to-right: A, B, ל (left of ש), ש (rightmost).
        let shinBounds = sortedByX[3].bounds

        let bidi0Proj = makeTextProject(document: bidiDoc, animators: [manualSequenceAnimator(progress: 0, properties: ["opacity": .number(0)])])
        #expect(drawnGlyphs(in: try evaluateText(in: bidi0Proj.project, compID: bidi0Proj.compID, at: .zero).list).isEmpty)

        // p = 45% (0.45 * 5 = 2.25) -> ranks 0, 1, 2 ("A", "B", " ") revealed -> 2 visible glyphs.
        let bidi45Proj = makeTextProject(document: bidiDoc, animators: [manualSequenceAnimator(progress: 45, properties: ["opacity": .number(0)])])
        let bidi45Glyphs = drawnGlyphs(in: try evaluateText(in: bidi45Proj.project, compID: bidi45Proj.compID, at: .zero).list)
        #expect(bidi45Glyphs.count == 2)

        // p = 70% (0.70 * 5 = 3.5) -> ranks 0..3 ("A", "B", " ", "ש") revealed -> 3 visible glyphs, including rightmost 'ש'.
        let bidi70Proj = makeTextProject(document: bidiDoc, animators: [manualSequenceAnimator(progress: 70, properties: ["opacity": .number(0)])])
        let bidi70Glyphs = drawnGlyphs(in: try evaluateText(in: bidi70Proj.project, compID: bidi70Proj.compID, at: .zero).list)
        #expect(bidi70Glyphs.count == 3)
        #expect(bidi70Glyphs.contains(where: { closeRect($0.bounds, shinBounds) }),
                "At 70% logical rank 3 ('ש', rightmost glyph) must appear before logical rank 4 ('ל').")

        // p = 100% -> matches plain.
        let bidi100Proj = makeTextProject(document: bidiDoc, animators: [manualSequenceAnimator(progress: 100, properties: ["opacity": .number(0)])])
        #expect(try evaluateText(in: bidi100Proj.project, compID: bidi100Proj.compID, at: .zero).list == bidiPlain.list)
    }

    /// Rule: Empty strings and lines of only spaces produce empty draw lists with zero diagnostics
    /// across all sequence progresses and unit types; one character ignores spread (unitPhase == progress).
    @Test func spacesOnlyEmptyStringAndSingleCharacter() throws {
        // Spaces-only string and empty string across unit kinds.
        for text in ["", "   "] {
            let doc = TextDocument(text: text, style: TextStyle(fontName: "HelveticaNeue", fontSize: 72))
            for unit in TextSelectorUnit.allCases {
                for p in [0.0, 50.0, 100.0] {
                    let proj = makeTextProject(document: doc, animators: [
                        manualSequenceAnimator(progress: p, spread: 100, unit: unit, properties: ["opacity": .number(0), "position": .vec2(0, 40)]),
                    ])
                    let result = try evaluateText(in: proj.project, compID: proj.compID, at: .zero)
                    #expect(result.diagnostics.isEmpty)
                    #expect(result.list.isEmpty)
                }
            }
        }

        // Multi-line text with a spaces-only middle line.
        let multi = TextDocument(text: "Hi\n   \nYo", style: TextStyle(fontName: "HelveticaNeue", fontSize: 60))
        let multiPlainProj = makeTextProject(document: multi)
        let multiPlain = try evaluateText(in: multiPlainProj.project, compID: multiPlainProj.compID, at: .zero)
        let multi0 = makeTextProject(document: multi, animators: [manualSequenceAnimator(progress: 0, properties: ["opacity": .number(0)])])
        #expect(drawnGlyphs(in: try evaluateText(in: multi0.project, compID: multi0.compID, at: .zero).list).isEmpty)
        let multi100 = makeTextProject(document: multi, animators: [manualSequenceAnimator(progress: 100, properties: ["opacity": .number(0)])])
        #expect(try evaluateText(in: multi100.project, compID: multi100.compID, at: .zero).list == multiPlain.list)

        // Single character: one unit ignores spread, so even at spread = 100 (hard steps)
        // unitPhase(p, rank: 0, count: 1, spread: 1) == p.
        let oneDoc = TextDocument(text: "X", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let onePlainProj = makeTextProject(document: oneDoc)
        let onePlain = try evaluateText(in: onePlainProj.project, compID: onePlainProj.compID, at: .zero)
        let onePlainGlyph = try #require(drawnGlyphs(in: onePlain.list).first)

        let oneHiddenProj = makeTextProject(document: oneDoc, animators: [manualSequenceAnimator(progress: 0, spread: 100, properties: ["opacity": .number(0)])])
        #expect(drawnGlyphs(in: try evaluateText(in: oneHiddenProj.project, compID: oneHiddenProj.compID, at: .zero).list).isEmpty)

        let dy = 80.0
        let oneMidProj = makeTextProject(document: oneDoc, animators: [manualSequenceAnimator(progress: 50, spread: 100, properties: ["position": .vec2(0, dy)])])
        let oneMidGlyph = try #require(drawnGlyphs(in: try evaluateText(in: oneMidProj.project, compID: oneMidProj.compID, at: .zero).list).first)
        #expect(close(oneMidGlyph.bounds.y - onePlainGlyph.bounds.y, dy * 0.5, tolerance: 0.25),
                "A single character ignores spread: at progress 50% (linear reveal) displacement must be half (\(dy * 0.5)).")

        let oneEndProj = makeTextProject(document: oneDoc, animators: [manualSequenceAnimator(progress: 100, spread: 100, properties: ["position": .vec2(0, dy)])])
        #expect(try evaluateText(in: oneEndProj.project, compID: oneEndProj.compID, at: .zero).list == onePlain.list)
    }
}

// MARK: - 2. Sequence clock semantics across 24, 29.97 and 60 fps

@Suite struct TextEdgeCaseClockTests {
    private static let rates: [FrameRate] = [.fps24, .fps29_97, .fps60]
    private static let sampleDoc = TextDocument(text: "Clock", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64))

    private func sequenceLayerAnimator(anchorID: String, duration: MediaTime, offset: MediaTime = .zero,
                                       polarityID: String? = nil, dy: Double = 100) -> TextAnimator {
        let timing = TextSequenceTiming(anchorID: anchorID, duration: duration, offset: offset)
        let selector = TextRangeSelector.sequence(
            unit: .characters, timing: timing, orderID: TextSequenceOrder.forward,
            responseID: TextSequenceResponse.linear, polarityID: polarityID,
            properties: ["spread": .number(0), "amount": .number(100)]
        )
        return TextAnimator(name: "Clock", selectors: [selector], properties: ["position": .vec2(0, dy)])
    }

    /// Rule: At 24, 29.97 and 60 fps, an `in` sequence starts on the in point's frame (weight 1)
    /// and is at rest `duration` later (weight 0), with identical content keys on held rest frames.
    @Test(arguments: rates)
    func inSequenceStartsAtInPointAndRestsAfterDuration(rate: FrameRate) throws {
        let dur = rate.time(ofFrame: 12)
        let inPt = rate.time(ofFrame: 10)
        let outPt = rate.time(ofFrame: 50)
        let dy = 100.0

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: rate.time(ofFrame: 60), inPoint: inPt, outPoint: outPt)
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: inPt)
        let plainY = unionBounds(drawnGlyphs(in: plainEval.list)).y

        let anim = makeTextProject(document: Self.sampleDoc, animators: [sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerIn, duration: dur, dy: dy)],
                                   frameRate: rate, duration: rate.time(ofFrame: 60), inPoint: inPt, outPoint: outPt)

        // On inPoint: p = 0 -> weight = 1 -> displaced by +dy.
        let atIn = try evaluateText(in: anim.project, compID: anim.compID, at: inPt)
        #expect(close(unionBounds(drawnGlyphs(in: atIn.list)).y - plainY, dy, tolerance: 0.25),
                "At \(rate.fps) fps, `in` sequence must start at full displacement on inPoint.")

        // Halfway: inPoint + 6 frames -> p = 0.5 -> displaced by +dy/2.
        let atMid = try evaluateText(in: anim.project, compID: anim.compID, at: inPt + rate.time(ofFrame: 6))
        #expect(close(unionBounds(drawnGlyphs(in: atMid.list)).y - plainY, dy * 0.5, tolerance: 0.25))

        // At inPoint + duration: p = 1 -> rest.
        let atRest = try evaluateText(in: anim.project, compID: anim.compID, at: inPt + dur)
        #expect(atRest.list == plainEval.list, "At \(rate.fps) fps, `in` sequence must rest at inPoint + duration.")

        // Held rest frames share identical content keys.
        let laterRest = try evaluateText(in: anim.project, compID: anim.compID, at: inPt + dur + rate.time(ofFrame: 5))
        #expect(laterRest.content.key == atRest.content.key)
    }

    /// Rule: At 24, 29.97 and 60 fps, an `out` sequence (`apply`) is at rest before `lastFrame - duration`
    /// and reaches its full end pose on the last visible frame (`outPoint - frameDuration`).
    @Test(arguments: rates)
    func outSequenceReachesEndPoseOnLastVisibleFrame(rate: FrameRate) throws {
        let dur = rate.time(ofFrame: 12)
        let inPt = rate.time(ofFrame: 5)
        let outPt = rate.time(ofFrame: 45)
        let lastFrame = outPt - rate.frameDuration
        let dy = 100.0

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: rate.time(ofFrame: 60), inPoint: inPt, outPoint: outPt)
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: inPt)
        let plainY = unionBounds(drawnGlyphs(in: plainEval.list)).y

        let anim = makeTextProject(document: Self.sampleDoc, animators: [sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerOut, duration: dur, dy: dy)],
                                   frameRate: rate, duration: rate.time(ofFrame: 60), inPoint: inPt, outPoint: outPt)

        let before = try evaluateText(in: anim.project, compID: anim.compID, at: lastFrame - dur)
        #expect(before.list == plainEval.list, "At \(rate.fps) fps, `out` sequence must rest at lastFrame - duration.")

        let half = try evaluateText(in: anim.project, compID: anim.compID, at: lastFrame - rate.time(ofFrame: 6))
        #expect(close(unionBounds(drawnGlyphs(in: half.list)).y - plainY, dy * 0.5, tolerance: 0.25))

        let end = try evaluateText(in: anim.project, compID: anim.compID, at: lastFrame)
        #expect(close(unionBounds(drawnGlyphs(in: end.list)).y - plainY, dy, tolerance: 0.25),
                "At \(rate.fps) fps, `out` sequence must reach full end pose on the last visible frame.")
    }

    /// Rule: A one-frame layer (`outPoint = inPoint + frameDuration`) is at rest for both `in` (reveal)
    /// and `out` (apply) sequence anchors so its text stays readable.
    @Test(arguments: rates)
    func oneFrameLayerIsAtRest(rate: FrameRate) throws {
        let inPt = rate.time(ofFrame: 10)
        let outPt = inPt + rate.frameDuration
        let dur = rate.time(ofFrame: 12)

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: rate.time(ofFrame: 30), inPoint: inPt, outPoint: outPt)
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: inPt)

        for anchor in [TextSequenceAnchor.layerIn, TextSequenceAnchor.layerOut] {
            let anim = makeTextProject(document: Self.sampleDoc,
                                       animators: [sequenceLayerAnimator(anchorID: anchor, duration: dur, dy: 120)],
                                       frameRate: rate, duration: rate.time(ofFrame: 30), inPoint: inPt, outPoint: outPt)
            let sample = try evaluateText(in: anim.project, compID: anim.compID, at: inPt)
            #expect(sample.list == plainEval.list, "One-frame layer with `\(anchor)` anchor must be at rest at \(rate.fps) fps.")
        }
    }

    /// Rule: A layer with negative `startTime` still anchors `in` to `inPoint` and `out` to `outPoint - frame`.
    @Test(arguments: rates)
    func negativeStartTimeAnchorsToVisibleEdges(rate: FrameRate) throws {
        let start = -rate.time(ofFrame: 20)
        let inPt = rate.time(ofFrame: 8)
        let outPt = rate.time(ofFrame: 48)
        let lastFrame = outPt - rate.frameDuration
        let dur = rate.time(ofFrame: 10)
        let dy = 80.0

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: rate.time(ofFrame: 60),
                                    startTime: start, inPoint: inPt, outPoint: outPt)
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: inPt)
        let plainY = unionBounds(drawnGlyphs(in: plainEval.list)).y

        let anim = makeTextProject(document: Self.sampleDoc, animators: [
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerIn, duration: dur, dy: dy),
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerOut, duration: dur, dy: dy),
        ], frameRate: rate, duration: rate.time(ofFrame: 60), startTime: start, inPoint: inPt, outPoint: outPt)

        let atIn = try evaluateText(in: anim.project, compID: anim.compID, at: inPt)
        #expect(close(unionBounds(drawnGlyphs(in: atIn.list)).y - plainY, dy, tolerance: 0.25))

        let middle = try evaluateText(in: anim.project, compID: anim.compID, at: inPt + dur)
        #expect(middle.list == plainEval.list)

        let atLast = try evaluateText(in: anim.project, compID: anim.compID, at: lastFrame)
        #expect(close(unionBounds(drawnGlyphs(in: atLast.list)).y - plainY, dy, tolerance: 0.25))
    }

    /// Rule: Trimming a layer after applying `in`/`out` sequences moves both gestures with the new edges.
    @Test(arguments: rates)
    func trimmedLayerMovesSequenceGestures(rate: FrameRate) throws {
        let dur = rate.time(ofFrame: 10)
        let dy = 90.0
        var built = makeTextProject(document: Self.sampleDoc, animators: [
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerIn, duration: dur, dy: dy),
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerOut, duration: dur, dy: dy),
        ], frameRate: rate, duration: rate.time(ofFrame: 80))

        let newIn = rate.time(ofFrame: 16)
        let newOut = rate.time(ofFrame: 64)
        built.project.compositions[0].setInPoint(newIn, of: [built.layerID], trimming: true)
        built.project.compositions[0].setOutPoint(newOut, of: [built.layerID], trimming: true)

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: rate.time(ofFrame: 80), inPoint: newIn, outPoint: newOut)
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: newIn)
        let plainY = unionBounds(drawnGlyphs(in: plainEval.list)).y

        let atNewIn = try evaluateText(in: built.project, compID: built.compID, at: newIn)
        #expect(close(unionBounds(drawnGlyphs(in: atNewIn.list)).y - plainY, dy, tolerance: 0.25))
        let atSettled = try evaluateText(in: built.project, compID: built.compID, at: newIn + dur)
        #expect(atSettled.list == plainEval.list)
        let atNewLast = try evaluateText(in: built.project, compID: built.compID, at: newOut - rate.frameDuration)
        #expect(close(unionBounds(drawnGlyphs(in: atNewLast.list)).y - plainY, dy, tolerance: 0.25))
    }

    /// Rule: Splitting a layer gives each half its own `inPoint` and `outPoint`, so both halves
    /// independently run their `in` and `out` sequences at their own visible boundaries.
    @Test(arguments: rates)
    func splitLayerGivesEachHalfItsOwnInAndOut(rate: FrameRate) throws {
        let dur = rate.time(ofFrame: 8)
        let dy = 100.0
        let total = rate.time(ofFrame: 80)
        let splitAt = rate.time(ofFrame: 40)
        var built = makeTextProject(document: Self.sampleDoc, animators: [
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerIn, duration: dur, dy: dy),
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerOut, duration: dur, dy: dy),
        ], frameRate: rate, duration: total)

        let created = built.project.compositions[0].splitLayers([built.layerID], at: splitAt)
        let upperID = try #require(created.first)
        let lowerID = built.layerID

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: total)
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: .zero)
        let plainY = unionBounds(drawnGlyphs(in: plainEval.list)).y

        // First half (0 ..< 40): starts at 0, rests at 20, exits on frame 39.
        let firstEnd = try evaluateText(in: built.project, compID: built.compID, layerID: lowerID, at: splitAt - rate.frameDuration)
        #expect(close(unionBounds(drawnGlyphs(in: firstEnd.list)).y - plainY, dy, tolerance: 0.25))

        // Second half (40 ..< 80): starts fresh on frame 40, rests at frame 48, exits on frame 79.
        let secondStart = try evaluateText(in: built.project, compID: built.compID, layerID: upperID, at: splitAt)
        #expect(close(unionBounds(drawnGlyphs(in: secondStart.list)).y - plainY, dy, tolerance: 0.25))
        let secondRest = try evaluateText(in: built.project, compID: built.compID, layerID: upperID, at: splitAt + dur)
        #expect(secondRest.list == plainEval.list)
        let secondEnd = try evaluateText(in: built.project, compID: built.compID, layerID: upperID, at: total - rate.frameDuration)
        #expect(close(unionBounds(drawnGlyphs(in: secondEnd.list)).y - plainY, dy, tolerance: 0.25))
    }

    /// Rule: Time-stretching a layer scales its sequence clock's duration so the gesture runs slower/faster
    /// in proportion to the stretch factor.
    @Test(arguments: rates)
    func timeStretchedLayerScalesSequenceClock(rate: FrameRate) throws {
        let dur = rate.time(ofFrame: 10)
        let dy = 100.0
        var built = makeTextProject(document: Self.sampleDoc, animators: [
            sequenceLayerAnimator(anchorID: TextSequenceAnchor.layerIn, duration: dur, dy: dy),
        ], frameRate: rate, duration: rate.time(ofFrame: 100), inPoint: .zero, outPoint: rate.time(ofFrame: 40))

        built.project.compositions[0].timeStretch([built.layerID], factor: 2, holding: .inPoint)

        let plain = makeTextProject(document: Self.sampleDoc, frameRate: rate, duration: rate.time(ofFrame: 100))
        let plainEval = try evaluateText(in: plain.project, compID: plain.compID, at: .zero)
        let plainY = unionBounds(drawnGlyphs(in: plainEval.list)).y

        // At original duration (10 frames), a 2x stretched sequence is only halfway (p = 0.5 -> +50 px).
        let halfway = try evaluateText(in: built.project, compID: built.compID, at: dur)
        #expect(close(unionBounds(drawnGlyphs(in: halfway.list)).y - plainY, dy * 0.5, tolerance: 0.25),
                "After 2x timeStretch, the sequence must be halfway at the original duration.")

        // At 2x duration (20 frames), it is at rest.
        let rest = try evaluateText(in: built.project, compID: built.compID, at: rate.time(ofFrame: 20))
        #expect(rest.list == plainEval.list, "After 2x timeStretch, the sequence must rest at 2x original duration.")
    }
}

// MARK: - 3. Catalog recipes across representative documents

@Suite struct TextEdgeCaseRecipeTests {
    private static func documents() -> [(name: String, document: TextDocument)] {
        let mixedRuns = [
            TextStyleRun(location: 0, length: 5, style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 56, fillColor: .white)),
            TextStyleRun(location: 6, length: 4, style: TextStyle(fontName: "HelveticaNeue", fontSize: 48, fillColor: RGBAColor(red: 0.4, green: 0.85, blue: 1))),
        ]
        return [
            ("one letter", TextDocument(text: "A", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))),
            ("headline", TextDocument(text: "Motion Graphics First", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64), justification: .center)),
            ("wrapped box", TextDocument(
                text: "The quick brown fox jumps over the lazy dog and lands cleanly on its baseline.",
                style: TextStyle(fontName: "HelveticaNeue", fontSize: 32),
                justification: .left, boxSize: Vec2(420, 260)
            )),
            ("mixed-script styled", TextDocument(
                text: "Hello שלום 2026",
                style: TextStyle(fontName: "HelveticaNeue", fontSize: 52),
                runs: mixedRuns, justification: .left
            )),
        ]
    }

    private func isPureEntrance(_ recipe: TextRecipe) -> Bool {
        recipe.familyID == "entrance" && recipe.outline == nil && recipe.effects.isEmpty
    }

    /// Rule: Every catalog recipe applied to one letter, a headline, a wrapped box paragraph, and
    /// mixed-script styled text validates cleanly, plans with zero diagnostics, and (for entrances)
    /// matches the plain text's rendered picture on the last frame.
    @Test func everyCatalogRecipeValidatesPlansAndEntrancesMatchPlainOnLastFrame() async throws {
        let services = try EngineServices()
        let recipes = TextRecipeCatalog.all
        #expect(!recipes.isEmpty)

        for (docName, doc) in Self.documents() {
            // Render the plain text reference once per document.
            let duration = seconds(3)
            let compSize = PixelSize(width: 640, height: 360)
            let plainBuilt = makeTextProject(document: doc, frameRate: .fps30, duration: duration, size: compSize)
            let lastFrame = duration - FrameRate.fps30.frameDuration
            let plainPlan = try #require(Evaluator(project: plainBuilt.project).plan(plainBuilt.compID, RenderRequest(time: lastFrame, scale: 1)))
            let plainFrame = try await services.compositor.render(plainPlan, sources: SourceFrames())
            let plainBytes = try bgraBytes(of: plainFrame)

            for recipe in recipes {
                let compDuration = max(duration, recipe.previewDuration)
                let recipeLastFrame = compDuration - FrameRate.fps30.frameDuration
                var built = makeTextProject(document: doc, frameRate: .fps30, duration: compDuration, size: compSize)
                try built.project.compositions[0].applyTextRecipe(recipe, to: built.layerID, at: .zero)

                let issues = built.project.validate()
                #expect(issues.isEmpty, "Recipe \(recipe.id) on \(docName) failed validation: \(issues.map(\.message))")

                let evaluator = Evaluator(project: built.project)
                let posterTime = FrameRate.fps30.floor(compDuration.scaled(by: recipe.posterPhase))
                for checkTime in [MediaTime.zero, posterTime, recipeLastFrame] {
                    let plan = try #require(evaluator.plan(built.compID, RenderRequest(time: checkTime, scale: 1)))
                    #expect(plan.diagnostics.isEmpty, "Recipe \(recipe.id) on \(docName) produced diagnostics at \(checkTime.seconds)s: \(plan.diagnostics)")
                }

                if isPureEntrance(recipe) {
                    let endPlan = try #require(evaluator.plan(built.compID, RenderRequest(time: recipeLastFrame, scale: 1)))
                    let endFrame = try await services.compositor.render(endPlan, sources: SourceFrames())
                    let endBytes = try bgraBytes(of: endFrame)
                    #expect(endBytes == plainBytes,
                            "Entrance recipe \(recipe.id) on \(docName) did not match plain text pixels on its last frame.")
                }
            }
        }
    }

    /// Rule: Em-based animator travel (`positionEm`) scales linearly with font size: tripling fontSize
    /// triples the displacement in pixels (both for a direct `positionEm` fixture and for catalog recipes
    /// using `positionEm`).
    @Test func fontSizeTriplingScalesEmBasedTravelByThree() throws {
        let smallSize = 36.0
        let largeSize = smallSize * 3
        let smallDoc = TextDocument(text: "Scale Em", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: smallSize))
        let largeDoc = TextDocument(text: "Scale Em", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: largeSize))

        // Direct `positionEm` fixture: weight 1 across all characters, positionEm = (0.5, 1.0).
        let emAnimator = TextAnimator(name: "Em", selectors: [], properties: ["positionEm": .vec2(0.5, 1.0)])
        func travel(doc: TextDocument, animator: TextAnimator) throws -> Vec2 {
            let plainP = makeTextProject(document: doc)
            let animP = makeTextProject(document: doc, animators: [animator])
            let plainBounds = unionBounds(drawnGlyphs(in: try evaluateText(in: plainP.project, compID: plainP.compID, at: .zero).list))
            let animBounds = unionBounds(drawnGlyphs(in: try evaluateText(in: animP.project, compID: animP.compID, at: .zero).list))
            return Vec2(animBounds.x - plainBounds.x, animBounds.y - plainBounds.y)
        }

        let smallDelta = try travel(doc: smallDoc, animator: emAnimator)
        let largeDelta = try travel(doc: largeDoc, animator: emAnimator)
        #expect(close(smallDelta.x, smallSize * 0.5, tolerance: 0.5) && close(smallDelta.y, smallSize * 1.0, tolerance: 0.5),
                "Expected positionEm (0.5, 1.0) at 36px to move by (18, 36), got (\(smallDelta.x), \(smallDelta.y)).")
        #expect(close(largeDelta.x, smallDelta.x * 3, tolerance: 1.0) && close(largeDelta.y, smallDelta.y * 3, tolerance: 1.0),
                "Tripling fontSize must triple positionEm travel: small=(\(smallDelta.x), \(smallDelta.y)), large=(\(largeDelta.x), \(largeDelta.y)).")

        // Every catalog recipe that uses `positionEm` (and no pixel `position`, `scale`, or `rotation` mixing)
        // must also scale its pixel displacement by 3x when fontSize triples.
        let emRecipes = TextRecipeCatalog.all.filter { recipe in
            recipe.animators.contains { $0.properties["positionEm"] != nil }
                && recipe.animators.allSatisfy {
                    $0.properties["position"] == nil && $0.properties["scale"] == nil
                        && $0.properties["rotation"] == nil && $0.properties["skew"] == nil
                }
        }
        #expect(!emRecipes.isEmpty)
        for recipe in emRecipes {
            let duration = max(seconds(2), recipe.previewDuration)
            var smallBuilt = makeTextProject(document: smallDoc, duration: duration)
            var largeBuilt = makeTextProject(document: largeDoc, duration: duration)
            try smallBuilt.project.compositions[0].applyTextRecipe(recipe, to: smallBuilt.layerID, at: .zero)
            try largeBuilt.project.compositions[0].applyTextRecipe(recipe, to: largeBuilt.layerID, at: .zero)

            let smallPlainProj = makeTextProject(document: smallDoc)
            let largePlainProj = makeTextProject(document: largeDoc)
            let smallPlain = unionBounds(drawnGlyphs(in: try evaluateText(in: smallPlainProj.project, compID: smallPlainProj.compID, at: .zero).list))
            let largePlain = unionBounds(drawnGlyphs(in: try evaluateText(in: largePlainProj.project, compID: largePlainProj.compID, at: .zero).list))

            // Sample at frame 0 (for reveal entrances, weight = 1) or posterPhase.
            let sampleTime = recipe.familyID == "exit" ? duration - FrameRate.fps30.frameDuration : .zero
            let smallAnim = unionBounds(drawnGlyphs(in: try evaluateText(in: smallBuilt.project, compID: smallBuilt.compID, at: sampleTime).list))
            let largeAnim = unionBounds(drawnGlyphs(in: try evaluateText(in: largeBuilt.project, compID: largeBuilt.compID, at: sampleTime).list))

            let dSmall = hypot(smallAnim.x - smallPlain.x, smallAnim.y - smallPlain.y)
            let dLarge = hypot(largeAnim.x - largePlain.x, largeAnim.y - largePlain.y)
            #expect(dSmall > 1, "Expected recipe \(recipe.id) to produce non-zero em travel at \(sampleTime.seconds)s.")
            #expect(close(dLarge, dSmall * 3, tolerance: max(1.0, dSmall * 0.05)),
                    "Recipe \(recipe.id): tripling fontSize must triple em travel (small=\(dSmall), large=\(dLarge)).")
        }
    }
}
