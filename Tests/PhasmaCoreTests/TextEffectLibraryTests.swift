// OWNER: Library workstream (T1). What the built-in text effects promise, as numbers: the parameter
// schema, the motion rules a designer would hold them to, and (with PHASMA_LIBRARY_DIR set) a graph
// per definition of one unit's position, scale, rotation, opacity and blur against time at 60 fps.
//
// The pose of one unit is computed here from the built animators with the engine's own selector
// arithmetic (`TextSequenceMath` for sequences, the documented wiggly noise), combined as
// `TextDrawing` combines animators: translations add, scales multiply, opacities multiply and clamp,
// blurs add. (The pictures are checked with the real engine in
// Tests/PhasmaIntegrationTests/TextRecipeLibraryEffectPictures.swift.)
//
// Run the graphs: PHASMA_LIBRARY_DIR=<dir> timeout 600 swift test -j 2 --filter TextEffectLibraryTests
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhasmaCore

// MARK: - One unit's pose, from the animators

/// Where one glyph sits in each kind of unit.
struct GlyphRanks {
    var character: (rank: Int, count: Int)
    var word: (rank: Int, count: Int)
    var line: (rank: Int, count: Int)

    func rank(_ unit: TextSelectorUnit) -> (rank: Int, count: Int) {
        switch unit {
        case .words: word
        case .lines: line
        default: character
        }
    }
}

/// A text as lines of words of letter counts, enough to rank its glyphs.
struct SampleShape {
    var name: String
    var lines: [[Int]]

    var glyphs: [GlyphRanks] {
        let characters = lines.joined().reduce(0, +), words = lines.joined().count
        var result: [GlyphRanks] = []
        var c = 0, w = 0
        for (l, line) in lines.enumerated() {
            for letters in line {
                for _ in 0..<letters {
                    result.append(GlyphRanks(character: (c, characters), word: (w, words), line: (l, lines.count)))
                    c += 1
                }
                w += 1
            }
        }
        return result
    }

    static let two = SampleShape(name: "two words", lines: [[5, 5]])
    static let four = SampleShape(name: "four words", lines: [[3, 5], [4, 6]])
    static let twelve = SampleShape(name: "twelve words", lines: [[3, 5, 5, 3, 5, 4, 3, 4, 3, 5, 4, 6]])
    static let letter = SampleShape(name: "one letter", lines: [[1]])
}

/// One glyph's displacement from its pose at rest.
struct UnitPose: Equatable {
    var position = Vec2.zero      // ems
    var scale = Vec2(1, 1)        // fractions
    var rotation = 0.0            // degrees
    var skew = 0.0
    var opacity = 1.0             // 0…1, after clamping
    var blur = 0.0                // pixels
    var tracking = 0.0            // thousandths of an em (the gap after this glyph)
    var tint = 0.0                // how far the fill has moved toward an animator's colour (its weight)

    /// How far the glyph is from rest, in pixels of 72 px type: travel, the extent a scale, turn or
    /// shear moves an edge half a letter (25 px) from the pivot, blur radius and spacing.
    var distance: Double {
        let toRadians = Double.pi / 180
        return hypot(position.x, position.y) * 72 + abs(scale.x - 1) * 25 + abs(scale.y - 1) * 25 + abs(rotation) * toRadians * 25
            + abs(skew) * toRadians * 25 + blur + abs(tracking) / 1000 * 72
    }

    /// The scalar channels, in pixels of 72 px type where they move ink.
    var channels: [String: Double] {
        let toRadians = Double.pi / 180
        return ["x": position.x * 72, "y": position.y * 72, "scale x": (scale.x - 1) * 25, "scale y": (scale.y - 1) * 25,
                "rotation": rotation * toRadians * 25, "skew": skew * toRadians * 25, "blur": blur, "tracking": tracking / 1000 * 72]
    }
}

enum UnitPoser {
    /// SplitMix64 (Steele, Lea & Flood, OOPSLA 2014), as the engine's StableRandom.
    struct SplitMix {
        var seed: UInt64
        mutating func next() -> UInt64 {
            seed &+= 0x9e3779b97f4a7c15
            var value = seed
            value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
            value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
            return value ^ (value >> 31)
        }
        mutating func signedUnit() -> Double { Double(next() >> 11) * 0x1p-52 - 1 }
    }

    static func number(_ selector: TextRangeSelector, _ id: String) -> Double {
        selector.property(id)?.base.number ?? 0
    }

    /// The selector's weight for a glyph at layer time `a` (seconds) on a layer whose in point is 0
    /// and whose last visible frame starts at `lastFrame` (seconds).
    static func weight(_ selector: TextRangeSelector, glyph: GlyphRanks, time a: Double, lastFrame: Double) -> Double {
        let (rank, count) = glyph.rank(selector.unit)
        switch selector.kindID {
        case TextSelectorKind.sequence:
            let p = TextSequenceMath.progress(selector.timing ?? TextSequenceTiming(), polarityID: selector.polarityID,
                                              layerTime: MediaTime(seconds: a), inPoint: .zero, lastFrame: MediaTime(seconds: lastFrame),
                                              manualProgress: number(selector, "progress") / 100)
            // Order: forward ranks as given, reverse from the end. (A seeded shuffle changes which
            // unit, not how one moves: forward ranks are used for it here.)
            let r = selector.orderID == TextSequenceOrder.reverse ? count - 1 - rank : rank
            let u = TextSequenceMath.unitPhase(progress: p, rank: r, count: count, spread: number(selector, "spread") / 100)
            let shaped = TextSequenceMath.response(selector.responseID, phase: u, dampingRatio: number(selector, "dampingRatio"),
                                                   cycles: number(selector, "cycles"), overshoot: number(selector, "overshoot") / 100,
                                                   bezier1: selector.property("bezier1")?.base.vec2 ?? Vec2(0.22, 1),
                                                   bezier2: selector.property("bezier2")?.base.vec2 ?? Vec2(0.36, 1))
            return TextSequenceMath.weight(polarityID: selector.polarityID, response: shaped,
                                           amount: min(max(number(selector, "amount") / 100, -1), 1))
        case TextSelectorKind.wiggly:
            let rate = number(selector, "wigglesPerSecond")
            let q = (rate == 0 ? 0 : a * rate) + number(selector, "temporalPhase") / 360
            let k = floor(q), t = q - k
            let loop = Int(min(max(number(selector, "loopKnots"), 0), 64))
            var current = UInt64(bitPattern: Int64(k)), next = current &+ 1
            if loop >= 2 {
                var m = Int64(k) % Int64(loop)
                if m < 0 { m += Int64(loop) }
                current = UInt64(m)
                next = (current + 1) % UInt64(loop)
            }
            let h = t * t * (3 - 2 * t)
            let seed = UInt64(min(max(number(selector, "randomSeed"), 0), 10_000))
            func noise(_ j: Int) -> Double {
                let channel = seed ^ (UInt64(bitPattern: Int64(j)) &* 0x9e3779b97f4a7c15)
                var first = SplitMix(seed: channel ^ (current &* 0xbf58476d1ce4e5b9))
                var second = SplitMix(seed: channel ^ (next &* 0xbf58476d1ce4e5b9))
                let x = first.signedUnit()
                return x + (second.signedUnit() - x) * h
            }
            let correlation = min(max(number(selector, "correlation") / 100, 0), 1)
            let own = noise(rank), shared = correlation > 0 ? noise(-1) : 0
            let n = own + (shared - own) * correlation
            let low = number(selector, "minAmount"), high = number(selector, "maxAmount")
            return (low + (high - low) * ((n + 1) / 2)) * min(max(number(selector, "amount") / 100, -1), 1) / 100
        default:
            Issue.record("the library uses only sequence and wiggly selectors (\(selector.kindID))")
            return 0
        }
    }

    /// An animator's combined weight for a glyph (`TextSelectorMode.combine`, the first seeding).
    static func weight(_ animator: TextAnimator, glyph: GlyphRanks, time: Double, lastFrame: Double) -> Double {
        var accumulator: Double?
        for selector in animator.selectors where selector.isSupported {
            let w = weight(selector, glyph: glyph, time: time, lastFrame: lastFrame)
            accumulator = accumulator.map { TextSelectorMode.combine(selector.modeID, $0, w) } ?? w
        }
        return accumulator ?? 1
    }

    static func pose(_ animators: [TextAnimator], glyph: GlyphRanks, time: Double, lastFrame: Double) -> UnitPose {
        var pose = UnitPose()
        for animator in animators where animator.isEnabled {
            let w = weight(animator, glyph: glyph, time: time, lastFrame: lastFrame)
            func value(_ id: String) -> PropertyValue? { animator.properties[id]?.base }
            if let v = value("positionEm")?.vec2 { pose.position = pose.position + v * w }
            if let v = value("scale")?.vec2 {
                pose.scale = Vec2(pose.scale.x * (1 + (v.x / 100 - 1) * w), pose.scale.y * (1 + (v.y / 100 - 1) * w))
            }
            if let v = value("rotation")?.number { pose.rotation += v * w }
            if let v = value("skew")?.number { pose.skew += v * w }
            if let v = value("opacity")?.number { pose.opacity *= min(max(1 + (v / 100 - 1) * w, 0), 1) }
            if let v = value("blur")?.vec2 { pose.blur += max(0, v.x * w) }
            if let v = value("tracking")?.number { pose.tracking += v * w }
            if value("fillColor") != nil { pose.tint += w }
        }
        return pose
    }
}

// MARK: - The library's rules

@Suite struct TextEffectLibraryTests {
    let entries = TextEffectLibrary.entries
    static let rate = 30.0

    func defaults(_ entry: TextEffectEntry) -> [String: PropertyValue] {
        Dictionary(uniqueKeysWithValues: entry.definition.descriptor.parameters.map { ($0.id, $0.defaultValue) })
    }

    func number(_ entry: TextEffectEntry, _ id: String) -> Double? { defaults(entry)[id]?.number }

    /// The layer an effect is judged on: long enough for the gesture with room either side.
    func layerLength(_ entry: TextEffectEntry) -> Double {
        switch entry.motion {
        case .loop: (number(entry, "period") ?? 2) * 2
        default: (number(entry, "duration") ?? 1) + (number(entry, "delay") ?? 0) + 1
        }
    }

    /// One glyph's pose at every frame (seconds → pose) at `rate` frames per second.
    func timeline(_ entry: TextEffectEntry, values: [String: PropertyValue]? = nil, glyph: GlyphRanks, rate: Double = rate,
                  length: Double? = nil) -> [(time: Double, pose: UnitPose)] {
        let animators = entry.definition.animators(values ?? defaults(entry))
        let length = length ?? layerLength(entry)
        let frames = Int((length * rate).rounded())
        let lastFrame = Double(frames - 1) / rate
        return (0..<frames).map { i in
            let t = Double(i) / rate
            return (t, UnitPoser.pose(animators, glyph: glyph, time: t, lastFrame: lastFrame))
        }
    }

    /// The window in which a glyph of an entrance moves: from the last moment it is still at its
    /// starting pose to the first moment after which it is exactly at rest. Nil when it never moves.
    func window(_ line: [(time: Double, pose: UnitPose)]) -> (start: Int, end: Int, from: Double)? {
        guard let first = line.first?.pose.distance, first > 0 else { return nil }
        let start = line.lastIndex { $0.pose.distance >= first * (1 - 1e-9) && $0.pose.distance > 0 } ?? 0
        guard let lastMoving = line.lastIndex(where: { $0.pose.distance > 1e-9 }), lastMoving + 1 < line.count else { return nil }
        return (start, lastMoving + 1, first)
    }

    // MARK: Schema

    @Test func aboutFortyEightDistinctlyNamedDefinitionsInSevenFamilies() throws {
        #expect((44...52).contains(entries.count), "\(entries.count) definitions")
        #expect(Set(entries.map(\.id)).count == entries.count, "ids are unique")
        #expect(Set(entries.map(\.definition.descriptor.name)).count == entries.count, "names are unique")
        let families = ["entrance": TextEffectFamily.entrances, "exit": TextEffectFamily.exits, "emphasis": TextEffectFamily.emphasis,
                        "loop": TextEffectFamily.loops, "focus": TextEffectFamily.focus, "mechanical": TextEffectFamily.mechanical,
                        "glitch": TextEffectFamily.glitch]
        let pattern = try Regex("^text\\.([a-z]+)\\.[a-z][A-Za-z0-9]*$")
        for entry in entries {
            let d = entry.definition.descriptor
            let match = try #require(d.id.wholeMatch(of: pattern), "\(d.id) is text.<family>.<name>")
            let family = String(try #require(match.output[1].substring))
            #expect(families[family] == d.group, "\(d.id) is listed under its family (\(d.group ?? "none"))")
            #expect(d.summary.hasSuffix(".") && !d.summary.contains("\n") && d.summary.count <= 130, "\(d.id): a one-line summary")
            #expect(d.kind == .text && d.category == TextEffects.category)
        }
        // Every family has something in it, in the browser's order.
        let listed = entries.compactMap(\.definition.descriptor.group)
        #expect(listed.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } } == TextEffectFamily.all, "families are contiguous, in order")
        // The kinds a person expects to find, each with a matching exit where it has one.
        for id in ["text.entrance.fadeIn", "text.entrance.slideIn", "text.entrance.popIn", "text.entrance.typewriter", "text.entrance.dropIn",
                   "text.entrance.spinIn", "text.focus.blurIn", "text.entrance.trackingIn", "text.exit.trackingOut", "text.emphasis.highlight",
                   "text.loop.wave", "text.loop.pulse", "text.loop.jitter", "text.exit.fadeOut", "text.exit.slideOut", "text.exit.popOut",
                   "text.exit.spinOut", "text.focus.blurOut", "text.exit.backspace", "text.exit.fallAway", "text.entrance.baselineRise"] {
            #expect(TextEffectLibrary.entry(id) != nil, "\(id)")
        }
    }

    @Test func fourToSevenParametersFromTheSharedVocabularyPrimaryFirst() {
        for entry in entries {
            let parameters = entry.definition.descriptor.parameters
            let ids = parameters.map(\.id)
            #expect((4...7).contains(parameters.count), "\(entry.id): \(parameters.count) parameters")
            #expect(Set(ids).count == ids.count, "\(entry.id)")
            #expect(ids.allSatisfy(TextEffectVocabulary.ids.contains), "\(entry.id): \(ids.filter { !TextEffectVocabulary.ids.contains($0) })")
            #expect(ids.first == (entry.motion == .loop ? "period" : "duration"), "\(entry.id): timing comes first")
            // Structure (what is counted, the order, the seed, the clip) comes after what moves.
            if let firstStructural = ids.firstIndex(where: TextEffectVocabulary.structural.contains) {
                #expect(ids[firstStructural...].allSatisfy { TextEffectVocabulary.structural.contains($0) }, "\(entry.id): \(ids)")
            }
            // A seed only where something is random.
            if ids.contains("seed") {
                let animators = entry.definition.animators(defaults(entry))
                let random = animators.flatMap(\.selectors).contains { $0.kindID == TextSelectorKind.wiggly || $0.orderID == TextSequenceOrder.seeded }
                #expect(random || ids.contains("order"), "\(entry.id) has a seed and nothing random")
            }
            // Each id keeps one meaning: its kind and unit are the same everywhere.
            for spec in parameters {
                let others = entries.flatMap(\.definition.descriptor.parameters).filter { $0.id == spec.id }
                #expect(others.allSatisfy { $0.kind == spec.kind && $0.unit == spec.unit }, "\(entry.id): \(spec.id)")
            }
            // Defaults are inside their own ranges.
            for spec in parameters {
                if let n = spec.defaultValue.number, let range = spec.range { #expect(range.contains(n), "\(entry.id): \(spec.id)") }
            }
        }
    }

    /// Pure, finite and supported for any values a person can set (every choice, the ends of every
    /// range, keyframed numbers outside them).
    @Test func buildersArePureAndSafeForAnyValues() {
        func stripped(_ list: [TextAnimator]) -> [TextAnimator] {
            let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
            return list.map { a in
                var a = a
                a.id = zero
                a.selectors = a.selectors.map { s in var s = s; s.id = zero; return s }
                return a
            }
        }
        for entry in entries {
            var variants: [[String: PropertyValue]] = [defaults(entry)]
            for spec in entry.definition.descriptor.parameters {
                switch spec.kind {
                case .number:
                    for n in [spec.range?.lowerBound ?? -1000, spec.range?.upperBound ?? 1000, -1e9, 1e9, .nan] {
                        var values = defaults(entry)
                        values[spec.id] = .number(n)
                        variants.append(values)
                    }
                case .choice:
                    for i in -1...spec.choices.count {
                        var values = defaults(entry)
                        values[spec.id] = .choice(i)
                        variants.append(values)
                    }
                case .bool:
                    var values = defaults(entry)
                    values[spec.id] = .bool(!(spec.defaultValue.bool ?? false))
                    variants.append(values)
                default:
                    break
                }
            }
            for values in variants {
                let animators = entry.definition.animators(values)
                #expect(!animators.isEmpty, "\(entry.id)")
                #expect(stripped(entry.definition.animators(values)) == stripped(animators), "\(entry.id) is pure")
                for animator in animators {
                    #expect(animator.selectors.allSatisfy { $0.isSupported }, "\(entry.id)")
                    let numbers = animator.properties.values.map(\.base) + animator.selectors.flatMap { $0.properties.values.map(\.base) }
                    for value in numbers {
                        let finite: Bool = switch value {
                        case .number(let n): n.isFinite
                        case .vec2(let v): v.x.isFinite && v.y.isFinite
                        default: true
                        }
                        #expect(finite, "\(entry.id): a value is not finite for \(values)")
                    }
                    for selector in animator.selectors where selector.kindID == TextSelectorKind.sequence {
                        #expect((selector.timing?.duration.ticks ?? 0) > 0, "\(entry.id)")
                        let spread = UnitPoser.number(selector, "spread")
                        #expect((0...100).contains(spread), "\(entry.id): spread \(spread)")
                    }
                }
            }
        }
    }

    /// The kind fixes the anchor: entrances reveal from the in point, exits apply on the last
    /// frame, emphasis applies from the in point, loops repeat. (A clockless "manual" selector that
    /// only picks a unit out is allowed anywhere.)
    @Test func theKindFixesTheAnchor() {
        for entry in entries {
            let selectors = entry.definition.animators(defaults(entry)).flatMap(\.selectors)
            let clocks = selectors.filter { $0.kindID == TextSelectorKind.sequence && $0.timing?.anchorID != TextSequenceAnchor.manual }
            let anchors = Set(clocks.compactMap(\.timing?.anchorID))
            switch entry.motion {
            case .entrance:
                #expect(anchors == [TextSequenceAnchor.layerIn], "\(entry.id): \(anchors)")
                #expect(selectors.allSatisfy { $0.kindID != TextSelectorKind.wiggly || UnitPoser.number($0, "wigglesPerSecond") == 0 },
                        "\(entry.id): an entrance holds still at rest")
            case .exit:
                #expect(anchors == [TextSequenceAnchor.layerOut], "\(entry.id): \(anchors)")
            case .emphasis:
                #expect(anchors == [TextSequenceAnchor.layerIn], "\(entry.id): \(anchors)")
                #expect(selectors.allSatisfy { $0.kindID != TextSelectorKind.wiggly || UnitPoser.number($0, "wigglesPerSecond") == 0 }, "\(entry.id)")
            case .loop:
                #expect(anchors.isSubset(of: [TextSequenceAnchor.repeat]), "\(entry.id): \(anchors)")
                #expect(!clocks.isEmpty || selectors.contains { $0.kindID == TextSelectorKind.wiggly }, "\(entry.id) moves")
            }
            #expect(entry.clips == entry.definition.animators(defaults(entry)).contains { $0.clipID == TextAnimatorClip.originalLine }, "\(entry.id)")
        }
    }

    // MARK: Motion

    /// Deliberate exceptions to the default durations, each for a reason (docs/round5/library.md).
    static let longEntrances: Set<String> = ["text.entrance.trackingIn", "text.entrance.typewriter", "text.focus.focusScan"]
    static let longExits: Set<String> = ["text.exit.trackingOut", "text.exit.backspace", "text.exit.lastWord"]

    @Test func defaultDurationsAndStaggers() {
        for entry in entries {
            let duration = number(entry, "duration")
            switch entry.motion {
            case .entrance where !Self.longEntrances.contains(entry.id):
                #expect((0.5...0.8).contains(duration ?? 0), "\(entry.id): an entrance lasts 15–24 frames (\(duration ?? 0) s)")
            case .exit where !Self.longExits.contains(entry.id):
                #expect((0.3...0.534).contains(duration ?? 0), "\(entry.id): an exit lasts 9–16 frames (\(duration ?? 0) s)")
            default:
                break
            }
            // Staggers 25–50%, except where the stagger is the shape itself: a band that reads
            // across (focus scan, wave, relay, fault window, ripple, focus wave, highlight, punch),
            // an outside-in collapse, or spacing that closes per line nearly together.
            let shaped: Set<String> = ["text.focus.focusScan", "text.focus.focusWave", "text.focus.collapse", "text.entrance.trackingIn",
                                       "text.exit.trackingOut", "text.loop.wave", "text.loop.relay", "text.loop.pulse", "text.glitch.faultWindow",
                                       "text.emphasis.ripple", "text.emphasis.highlight", "text.emphasis.punch", "text.emphasis.shake",
                                       "text.loop.sway"]
            if let stagger = number(entry, "stagger"), !shaped.contains(entry.id) {
                #expect((25...50).contains(stagger), "\(entry.id): stagger \(stagger)%")
            }
        }
    }

    /// More units mean tighter spacing, never a longer animation: on two, four and twelve words the
    /// last unit is at rest by the end of the duration (after the delay), and an exit's first unit
    /// starts no earlier than a duration before the last frame.
    @Test func theWholeGestureFitsItsDurationOnAnyText() {
        for entry in entries where entry.motion != .loop {
            let duration = number(entry, "duration") ?? 1, delay = number(entry, "delay") ?? 0
            let slack = 1.5 / Self.rate
            for shape in [SampleShape.two, .four, .twelve, .letter] {
                var settled = 0.0, started = Double.infinity
                for glyph in shape.glyphs {
                    let line = timeline(entry, glyph: glyph)
                    let rest = entry.motion == .exit ? line.first!.pose : line.last!.pose
                    if entry.motion == .exit {
                        if let i = line.firstIndex(where: { $0.pose != rest }) { started = min(started, line[i].time) }
                    } else if let i = line.lastIndex(where: { $0.pose != rest }) {
                        settled = max(settled, line[i].time)
                    }
                }
                if entry.motion == .exit {
                    let lastFrame = layerLength(entry) - 1 / Self.rate
                    #expect(started >= lastFrame - duration - slack, "\(entry.id) on \(shape.name) starts at \(started) s")
                } else {
                    #expect(settled <= delay + duration + slack, "\(entry.id) on \(shape.name) still moves at \(settled) s")
                }
            }
        }
    }

    /// At rest an entrance is the plain text, an exit starts from it, and an emphasis starts from it;
    /// a one-frame layer is at rest for every kind but a loop.
    @Test func restPoses() {
        for entry in entries {
            for shape in [SampleShape.two, .four, .twelve] {
                for glyph in shape.glyphs {
                    let line = timeline(entry, glyph: glyph)
                    switch entry.motion {
                    case .entrance:
                        #expect(line.last!.pose == UnitPose(), "\(entry.id) on \(shape.name) ends on the plain text")
                    case .exit:
                        #expect(line.first!.pose == UnitPose(), "\(entry.id) on \(shape.name) starts from the plain text")
                        #expect(line.last!.pose.opacity == 0 || line.last!.pose.distance > 0 || entry.id == "text.exit.lastWord",
                                "\(entry.id) on \(shape.name) is gone on the last frame")
                    case .emphasis:
                        #expect(line.first!.pose == UnitPose(), "\(entry.id) on \(shape.name) starts from the plain text")
                    case .loop:
                        break
                    }
                    if entry.motion != .loop {
                        let animators = entry.definition.animators(defaults(entry))
                        #expect(UnitPoser.pose(animators, glyph: glyph, time: 0, lastFrame: 0) == UnitPose(), "\(entry.id): one frame is at rest")
                    }
                }
            }
        }
    }

    /// Entrances that land (exceptions: a fall under gravity, a stamp's accelerating impact, a blade
    /// at constant speed, hard cuts, a band of focus that reads across the line):
    /// 80% of the way within the first 55% of each unit's window; the last two frames move less
    /// than half a pixel at 72 px type; the unit is opaque before it settles.
    static let unlandedEntrances: Set<String> = ["text.entrance.dropIn", "text.mechanical.guillotine", "text.entrance.typewriter",
                                                 "text.glitch.flickerOn", "text.focus.focusScan", "text.mechanical.stamp"]

    @Test func entrancesArriveEarlyAndLandStill() {
        for entry in entries where entry.motion == .entrance && !Self.unlandedEntrances.contains(entry.id) {
            for shape in [SampleShape.two, .four, .twelve] {
                for (index, glyph) in shape.glyphs.enumerated() {
                    let line = timeline(entry, glyph: glyph)
                    guard let window = window(line) else { continue }
                    let span = Double(window.end - window.start)
                    let at55 = window.start + Int((0.55 * span).rounded(.down))
                    let remaining = line[at55].pose.distance / window.from
                    #expect(remaining <= 0.2, "\(entry.id) on \(shape.name), glyph \(index): \(Int((1 - remaining) * 100))% done at 55% of its window")
                    let lastTwo = line[max(window.end - 2, 0)].pose.distance
                    #expect(lastTwo < 0.5, "\(entry.id) on \(shape.name), glyph \(index): \(lastTwo) px in the last two frames")
                    if let full = line.firstIndex(where: { $0.pose.opacity >= 0.999 }), line[full...].allSatisfy({ $0.pose.opacity >= 0.999 }) {
                        #expect(full <= window.end, "\(entry.id) on \(shape.name), glyph \(index): opaque at frame \(full), settled at \(window.end)")
                    }
                    #expect(line.allSatisfy { (0...1).contains($0.pose.opacity) })
                }
            }
        }
    }

    /// A landing with an overshoot peaks 4–10% past rest on its main channel, crosses rest at most
    /// twice and settles; the overshoot parameter is the true peak.
    @Test func overshootsAreSmallAndQuick() {
        let glyph = SampleShape.four.glyphs[8]
        for entry in entries where entry.motion == .entrance {
            guard let overshoot = number(entry, "overshoot"), overshoot > 0 else { continue }
            let line = timeline(entry, glyph: glyph, rate: 240)
            let start = line[0].pose.channels
            guard let main = start.max(by: { abs($0.value) < abs($1.value) }), main.value != 0 else { continue }
            let progress = line.map { 1 - ($0.pose.channels[main.key] ?? 0) / main.value }
            let peak = progress.max()! - 1
            #expect((0.04...0.10).contains(peak), "\(entry.id): peaks \(peak * 100)% past rest on \(main.key)")
            #expect(abs(peak - overshoot / 100) < 0.012 || main.key == "rotation" || main.key.hasPrefix("scale"),
                    "\(entry.id): the peak \(peak) is the overshoot \(overshoot)%")
            let signs = progress.map { $0 - 1 }.filter { abs($0) > 0.002 }.map { $0 > 0 }
            let crossings = zip(signs, signs.dropFirst()).filter { $0 != $1 }.count
            #expect(crossings <= 2, "\(entry.id): crosses rest \(crossings) times")
        }
        // The curve itself: the overshoot is the peak, exactly.
        for m in [0.04, 0.07, 0.1, 0.2] {
            guard case .bezier(let a, let b) = TextCurve.arrive(overshoot: m) else { Issue.record("a Bézier"); continue }
            let peak = stride(from: 0.0, through: 1.0, by: 0.0005).map {
                TextSequenceMath.response(TextSequenceResponse.customBezier, phase: $0, bezier1: a, bezier2: b)
            }.max()!
            #expect(abs(peak - 1 - m) < 2e-4, "peak \(peak) for \(m)")
            guard case .bezier(let c, let d) = TextCurve.depart(anticipation: m) else { Issue.record("a Bézier"); continue }
            let dip = stride(from: 0.0, through: 1.0, by: 0.0005).map {
                TextSequenceMath.response(TextSequenceResponse.customBezier, phase: $0, bezier1: c, bezier2: d)
            }.min()!
            #expect(abs(dip + m) < 2e-4, "dip \(dip) for \(m)")
        }
    }

    /// Exits leave from rest: the first frames of each unit's departure move gently (no jump), and
    /// the unit is still mostly opaque when it starts to move.
    @Test func exitsLeaveFromRest() {
        // (Backspace has no travel; Scatter Cut jolts on purpose.)
        for entry in entries where entry.motion == .exit && !["text.exit.backspace", "text.glitch.scatter"].contains(entry.id) {
            for (index, glyph) in SampleShape.four.glyphs.enumerated() {
                let line = timeline(entry, glyph: glyph)
                guard let first = line.firstIndex(where: { $0.pose != UnitPose() }) else { continue }
                let firstStep = line[first].pose.distance
                #expect(firstStep < 4, "\(entry.id), glyph \(index): jumps \(firstStep) px on its first frame of motion")
                if line[first].pose.distance > 0 { #expect(line[first].pose.opacity > 0.5, "\(entry.id), glyph \(index)") }
            }
        }
    }

    @Test func dropInBouncesAsHighAsItSays() {
        let entry = try! #require(TextEffectLibrary.entry("text.entrance.dropIn"))
        let glyph = SampleShape.four.glyphs[0]
        for bounce in [0.0, 12, 25] {
            var values = defaults(entry)
            values["bounce"] = .number(bounce)
            let ys = timeline(entry, values: values, glyph: glyph, rate: 480).map(\.pose.position.y)
            // Frames never land exactly on the contact: it is where the fall stops descending.
            let contact = ys.indices.dropLast().first { ys[$0 + 1] < ys[$0] - 1e-12 } ?? ys.count - 1
            let rebound = -(ys[contact...].min() ?? 0)
            #expect(abs(rebound - 0.6 * bounce / 100) < 0.004, "bounce \(bounce)%: rises \(rebound) em after landing")
            #expect(ys.allSatisfy { $0 <= 1e-12 }, "it never passes the baseline")
        }
    }

    /// Loops: value and velocity agree at the seam.
    @Test func loopsAreSeamless() {
        for entry in entries where entry.motion == .loop {
            let period = number(entry, "period") ?? 2
            let animators = entry.definition.animators(defaults(entry))
            let h = 1e-4
            for glyph in SampleShape.four.glyphs {
                func at(_ t: Double) -> UnitPose { UnitPoser.pose(animators, glyph: glyph, time: t, lastFrame: 100) }
                for (key, value) in at(period).channels {
                    let later = at(2 * period).channels[key] ?? 0
                    #expect(abs(value - later) < 1e-6, "\(entry.id): \(key) differs at the seam")
                    let v0 = ((at(period + h).channels[key] ?? 0) - (at(period - h).channels[key] ?? 0)) / (2 * h)
                    let v1 = ((at(2 * period + h).channels[key] ?? 0) - (at(2 * period - h).channels[key] ?? 0)) / (2 * h)
                    #expect(abs(v0 - v1) < 1e-3 * max(1, abs(v0)), "\(entry.id): \(key)'s velocity differs at the seam")
                }
                #expect(abs(at(period).opacity - at(2 * period).opacity) < 1e-9)
                #expect(abs(at(period).tint - at(2 * period).tint) < 1e-9)
            }
        }
    }

    /// No two definitions a person couldn't tell apart: definitions that touch the same channels,
    /// count the same units and run the same way must move differently on the four-word title.
    @Test func neighboursAreDistinct() {
        struct Signature: Hashable { var channels: Set<String>; var unit: String; var motion: TextEffectMotion }
        func signature(_ entry: TextEffectEntry) -> Signature {
            let animators = entry.definition.animators(defaults(entry))
            let channels = Set(animators.flatMap(\.properties.keys).filter { $0 != "anchorPointEm" })
            return Signature(channels: channels, unit: animators.first?.selectors.first?.unit.rawValue ?? "", motion: entry.motion)
        }
        let glyphs = SampleShape.four.glyphs
        let keys = ["x", "y", "scale x", "scale y", "rotation", "skew", "blur", "tracking"]
        /// Per frame, every channel of every third glyph (opacity and tint as 30 px at full).
        func profile(_ entry: TextEffectEntry) -> [[Double]] {
            let lines = glyphs.indices.filter { $0 % 3 == 0 }.map { timeline(entry, glyph: glyphs[$0], length: 2.4) }
            return lines[0].indices.map { f in
                lines.flatMap { line in
                    let pose = line[f].pose
                    return keys.map { pose.channels[$0] ?? 0 } + [pose.opacity * 30, pose.tint * 30]
                }
            }
        }
        let groups = Dictionary(grouping: entries, by: signature)
        for (_, group) in groups where group.count > 1 {
            for (i, a) in group.enumerated() {
                for b in group[(i + 1)...] {
                    let pa = profile(a), pb = profile(b)
                    // Only the frames where either is moving: time at rest says nothing.
                    let active = pa.indices.filter { pa[$0] != pa.last! || pb[$0] != pb.last! }
                    let difference = active.map { f in zip(pa[f], pb[f]).map { abs($0 - $1) }.max() ?? 0 }.reduce(0, +)
                        / Double(max(active.count, 1))
                    #expect(difference > 3, "\(a.id) and \(b.id) move almost alike (\(difference))")
                }
            }
        }
    }

    // MARK: On a layer

    private func layer(_ text: String, frames: Int?, in comp: Composition) -> Layer {
        var layer = Layer.text(TextDocument(text: text), in: comp)
        if let frames { layer.outPoint = layer.inPoint + MediaTime(ticks: comp.frameRate.frameDuration.ticks * Int64(frames)) }
        return layer
    }

    /// Every definition applies to a one-letter layer and a one-frame layer, validates, and converts
    /// to plain animators.
    @Test func everyDefinitionAppliesToOneLetterAndOneFrameAndConverts() throws {
        TextEffects.registerDescriptors()
        for entry in entries {
            for (text, frames) in [("x", nil), ("Two lines\nof text, here.", 1), ("x", 1), ("A title", 2)] as [(String, Int?)] {
                var comp = Composition(name: "C", size: .hd1080, duration: MediaTime(seconds: 4))
                var target = layer(text, frames: frames, in: comp)
                let effect = try #require(EffectCatalog.descriptor(for: entry.id)).makeInstance()
                target.effects = [effect]
                comp.layers = [target]
                var project = Project(name: "P")
                project.compositions = [comp]
                #expect(project.validate().filter { $0.severity == .error }.isEmpty, "\(entry.id) on “\(text)”")
                var converted = comp
                try converted.convertTextEffectToAnimators(effect: effect.id, layer: target.id)
                let animators = converted.layers[0].source.text?.animators ?? []
                #expect(animators.count == entry.definition.animators(defaults(entry)).count, "\(entry.id)")
                project.compositions = [converted]
                #expect(project.validate().filter { $0.severity == .error }.isEmpty, "\(entry.id) converted")
            }
        }
    }

    // MARK: Graphs (PHASMA_LIBRARY_DIR)

    @Test func curveGraphs() throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_DIR"] else { return }
        let root = URL(fileURLWithPath: directory).appendingPathComponent("curves")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let only = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_ONLY"].map { $0.split(separator: ",").map(String.init) }
        var cells: [CGImage] = []
        for entry in entries {
            if let only, !only.contains(where: { entry.id.hasPrefix($0) }) { continue }
            let image = try CurvePlot.draw(entry: entry, timelines: [0, 8, 17].map { timeline(entry, glyph: SampleShape.four.glyphs[$0], rate: 60) })
            try CurvePlot.write(image, to: root.appendingPathComponent("\(entry.id).png"))
            cells.append(image)
        }
        try CurvePlot.write(CurvePlot.grid(cells, columns: 6), to: root.appendingPathComponent("all-curves.png"))
    }
}

/// Small multiples of one unit's channels against frames at 60 fps: the first, a middle and the last
/// glyph of a four-word, two-line title, each in its own shade.
enum CurvePlot {
    static let size = (width: 560, height: 420)

    static func draw(entry: TextEffectEntry, timelines: [[(time: Double, pose: UnitPose)]]) throws -> CGImage {
        let (width, height) = size
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.08, green: 0.085, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        label(context, "\(entry.definition.descriptor.name)  ·  \(entry.id)  ·  \(entry.motion.rawValue)", x: 10, y: height - 20, size: 13)
        // Channels: travel (px at 72 px type), scale (%), turn (°), blur (px), opacity (%), tint.
        let channels: [(String, (UnitPose) -> Double)] = [
            ("travel px", { hypot($0.position.x, $0.position.y) * 72 * ($0.position.y > 0 || ($0.position.y == 0 && $0.position.x < 0) ? -1 : 1) }),
            ("scale x %", { $0.scale.x * 100 }),
            ("scale y %", { $0.scale.y * 100 }),
            ("rotation °", { $0.rotation + $0.skew }),
            ("blur / tracking", { $0.blur + $0.tracking / 20 }),
            ("opacity %", { $0.opacity * 100 }),
            ("tint", { $0.tint * 100 }),
        ]
        let used = channels.filter { channel in timelines.contains { line in Set(line.map { channel.1($0.pose) }).count > 1 } }
        let rows = max(used.count, 1)
        let top = Double(height - 34), plotHeight = (top - 22) / Double(rows)
        let frames = timelines.first?.count ?? 1
        let left = 92.0, right = Double(width) - 12
        let shades: [(Double, Double, Double)] = [(0.35, 0.8, 1), (1, 0.62, 0.25), (0.55, 1, 0.55)]
        for (r, channel) in used.enumerated() {
            let y0 = top - Double(r + 1) * plotHeight + 6, y1 = top - Double(r) * plotHeight - 6
            let values = timelines.flatMap { $0.map { channel.1($0.pose) } }
            var lo = values.min() ?? 0, hi = values.max() ?? 1
            if hi - lo < 1e-9 { lo -= 1; hi += 1 }
            let pad = (hi - lo) * 0.08
            lo -= pad; hi += pad
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.04)
            context.fill(CGRect(x: left, y: y0, width: right - left, height: y1 - y0))
            label(context, channel.0, x: 8, y: Int((y0 + y1) / 2) - 4, size: 10)
            label(context, String(format: "%.1f", hi - pad), x: 8, y: Int(y1) - 10, size: 8)
            label(context, String(format: "%.1f", lo + pad), x: 8, y: Int(y0) + 2, size: 8)
            // Frame ticks every 6 frames (a tenth of a second), heavier every 30.
            for f in stride(from: 0, to: frames, by: 6) {
                let x = left + (right - left) * Double(f) / Double(max(frames - 1, 1))
                context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: f % 30 == 0 ? 0.18 : 0.06)
                context.stroke(CGRect(x: x, y: y0, width: 0, height: y1 - y0))
            }
            for (i, line) in timelines.enumerated() {
                let shade = shades[i % shades.count]
                context.setStrokeColor(red: shade.0, green: shade.1, blue: shade.2, alpha: 0.95)
                context.setLineWidth(1.4)
                for (f, sample) in line.enumerated() {
                    let x = left + (right - left) * Double(f) / Double(max(frames - 1, 1))
                    let y = y0 + (y1 - y0) * (channel.1(sample.pose) - lo) / (hi - lo)
                    if f == 0 { context.move(to: CGPoint(x: x, y: y)) } else { context.addLine(to: CGPoint(x: x, y: y)) }
                }
                context.strokePath()
            }
        }
        label(context, "\(frames) frames at 60 fps · ticks every 6 frames", x: Int(left), y: 6, size: 9)
        return try #require(context.makeImage())
    }

    static func label(_ context: CGContext, _ text: String, x: Int, y: Int, size: Double) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Menlo" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.85, green: 0.86, blue: 0.9, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }

    static func grid(_ cells: [CGImage], columns: Int) throws -> CGImage {
        let (w, h) = (size.width / 2, size.height / 2)
        let rows = (cells.count + columns - 1) / columns
        let context = try #require(CGContext(data: nil, width: max(columns * w, 1), height: max(rows * h, 1), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .high
        for (i, cell) in cells.enumerated() {
            let r = i / columns, c = i % columns
            context.draw(cell, in: CGRect(x: c * w, y: (rows - 1 - r) * h, width: w, height: h))
        }
        return try #require(context.makeImage())
    }

    static func write(_ image: CGImage, to url: URL) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
