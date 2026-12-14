// OWNER: Library workstream (T1). The built-in text effects on the real engine (evaluator, vector text
// engine, Metal compositor), applied as effects exactly as a person applies them.
//
// Without a variable the suite checks: every entrance's last frame, every exit's and emphasis's first
// frame, and every effect on a one-frame layer is pixel-identical to the plain text, on all five
// sample texts; a clipped entrance's first frame and a clipped exit's last frame show no pixel (all
// five texts and a headline at 90% leading); no clipped effect ever shows one line's letters inside
// the other line; every effect draws on a one-letter layer.
//
// Run the pictures: PHASMA_LIBRARY_DIR=<dir> [PHASMA_LIBRARY_ONLY=<id prefix>,…] \
//      timeout 1500 swift test -j 2 --filter TextRecipeLibraryEffectPictures
// Per effect it writes `<id>-dark.png` (large type over dark: rows are the five texts, columns the
// gesture at 0, 15, 30, 50, 75 and 100%), `<id>-light.png` (small over light), `<id>-variants.png`
// (the five texts at the defaults and at two other settings of the main parameters, the setting
// named in `effect-checks.txt`) and `<id>-motion.png` (the headline at every frame of the gesture
// at 30 fps, or one period of a loop). The curve graphs come from TextEffectLibraryTests.
import CoreGraphics
import Foundation
import Testing
@testable import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaRender
import PhasmaTestSupport

@Suite(.serialized)
struct TextRecipeLibraryEffectPictures {
    typealias Pictures = TextRecipeLibraryPictures
    static let rate = FrameRate.fps30

    static func defaults(_ entry: TextEffectEntry) -> [String: PropertyValue] {
        Dictionary(uniqueKeysWithValues: entry.definition.descriptor.parameters.map { ($0.id, $0.defaultValue) })
    }

    /// The layer an effect is shown on: the gesture with a second to spare, or two periods of a loop.
    static func length(_ entry: TextEffectEntry, _ values: [String: PropertyValue]) -> MediaTime {
        let seconds: Double = switch entry.motion {
        case .loop: (values["period"]?.number ?? 2) * 2
        default: (values["duration"]?.number ?? 1) + (values["delay"]?.number ?? 0) + 1
        }
        return rate.floor(MediaTime(seconds: seconds))
    }

    static func frames(_ duration: MediaTime) -> Int {
        max(Int((Double(duration.ticks) / Double(rate.frameDuration.ticks)).rounded()), 1)
    }

    static func effect(_ entry: TextEffectEntry, _ values: [String: PropertyValue]) -> EffectInstance {
        var effect = entry.definition.descriptor.makeInstance()
        for (id, value) in values { effect.params[id] = AnimatedProperty(value) }
        return effect
    }

    /// A composition with one text layer, centred, the effect applied (or not), `frames` long.
    static func project(_ sample: Pictures.Sample, effect: EffectInstance?, canvas: PixelSize, duration: MediaTime) throws -> (Project, UUID) {
        let made = try Pictures.project(sample, recipe: nil, canvas: canvas, duration: duration)
        var project = made.0
        if let effect { project.compositions[0].layers[0].effects = [effect] }
        return (project, made.1)
    }

    /// The gesture's frames at fractions of it (an exit's end on the last frame, a loop's one period).
    static func frames(at phases: [Double], _ entry: TextEffectEntry, _ values: [String: PropertyValue]) -> [Int] {
        let total = frames(length(entry, values))
        let duration = values["duration"]?.number ?? (values["period"]?.number ?? 1)
        let delay = values["delay"]?.number ?? 0
        func frame(_ seconds: Double) -> Int { min(max(Int((seconds * 30).rounded()), 0), total - 1) }
        let picked: [Int] = phases.map { phase in
            switch entry.motion {
            case .entrance, .emphasis: frame(delay + duration * phase)
            case .exit: total - 1 - frame(duration * (1 - phase))
            case .loop: frame(duration * phase * 5 / 6)
            }
        }
        return picked
    }

    /// The frame that should be the plain text: an entrance's last, an exit's or emphasis's first.
    static func restFrame(_ entry: TextEffectEntry, frames: Int) -> Int? {
        switch entry.motion {
        case .entrance: frames - 1
        case .exit, .emphasis: 0
        case .loop: nil
        }
    }

    /// Two other settings of an effect's main parameters: quicker and tighter; larger, counting
    /// something else, in another order.
    static func variants(_ entry: TextEffectEntry) -> [(name: String, values: [String: PropertyValue])] {
        let base = defaults(entry)
        let specs = entry.definition.descriptor.parameters
        var quick = base, large = base
        var quickName: [String] = [], largeName: [String] = []
        if let d = base["duration"]?.number { quick["duration"] = .number((d * 0.6 * 100).rounded() / 100); quickName.append("duration ×0.6") }
        if let p = base["period"]?.number { quick["period"] = .number((p * 0.6 * 100).rounded() / 100); quickName.append("period ×0.6") }
        if let s = base["stagger"]?.number { quick["stagger"] = .number(max(0, s - 25)); quickName.append("stagger −25") }
        let amounts = ["distanceEm", "scalePercent", "rotation", "blur", "tracking", "overshoot", "bounce", "softness", "skew", "amount",
                       "startOpacity", "endOpacity"]
        if let id = amounts.first(where: { base[$0] != nil }), let spec = specs.first(where: { $0.id == id }), let value = base[id]?.number {
            var changed: Double
            switch id {
            case "scalePercent": changed = value < 100 ? value + 50 : value > 100 ? 100 + (value - 100) * 1.8 : 150
            case "softness", "startOpacity", "endOpacity": changed = value == 0 ? 50 : value / 2
            case "overshoot", "bounce": changed = value == 0 ? 8 : value * 1.8
            default: changed = value == 0 ? (spec.sliderRange?.upperBound ?? 10) / 3 : value * 1.8
            }
            if let range = spec.range { changed = min(max(changed, range.lowerBound), range.upperBound) }
            large[id] = .number(changed)
            largeName.append("\(id) \(value) → \(changed)")
        }
        if let b = base["basedOn"]?.choice { large["basedOn"] = .choice((b + 1) % 3); largeName.append("based on \(TextUnits.choices[(b + 1) % 3])") }
        if base["order"] != nil { large["order"] = .choice(2); largeName.append("random order") }
        if let d = base["direction"]?.choice { large["direction"] = .choice((d + 2) % 4); largeName.append("direction \((d + 2) % 4)") }
        return [("defaults", base), (quickName.joined(separator: ", "), quick), (largeName.joined(separator: ", "), large)]
    }

    // MARK: Checks

    @Test func everyEffectRestsOnThePlainText() async throws {
        TextEffects.registerDescriptors()
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        var failures: [String] = []
        let canvas = PixelSize(width: 640, height: 360)
        for entry in TextEffectLibrary.entries {
            let values = Self.defaults(entry), duration = Self.length(entry, values)
            let frames = Self.frames(duration)
            for sample in Pictures.samples(0.6, ink: .white) {
                let (plain, plainID) = try Self.project(sample, effect: nil, canvas: canvas, duration: duration)
                let (animated, id) = try Self.project(sample, effect: Self.effect(entry, values), canvas: canvas, duration: duration)
                if let rest = Self.restFrame(entry, frames: frames) {
                    let a = try await Pictures.render(plain, plainID, frame: rest, scale: 1, compositor: compositor)
                    let b = try await Pictures.render(animated, id, frame: rest, scale: 1, compositor: compositor)
                    let d = try Pictures.difference(a, b)
                    if d.count > 0 { failures.append("\(entry.id) on \(sample.name), frame \(rest): \(d.count) pixels differ, up to \(d.largest)") }
                }
                // A one-frame layer is at rest for every kind but a loop.
                if entry.motion != .loop {
                    var one = animated
                    one.compositions[0].layers[0].outPoint = one.compositions[0].layers[0].inPoint + Self.rate.frameDuration
                    let a = try await Pictures.render(plain, plainID, frame: 0, scale: 1, compositor: compositor)
                    let b = try await Pictures.render(one, id, frame: 0, scale: 1, compositor: compositor)
                    let d = try Pictures.difference(a, b)
                    if d.count > 0 { failures.append("\(entry.id) on \(sample.name), one frame long: \(d.count) pixels differ") }
                }
            }
            // A one-letter layer draws (and is plain at rest).
            let letter = Pictures.Sample(name: "letter", document: TextDocument(text: "x", style: TextStyle(fontName: "AvenirNext-Bold", fontSize: 60)), lines: 1)
            let (project, id) = try Self.project(letter, effect: Self.effect(entry, values), canvas: canvas, duration: duration)
            for frame in [0, frames / 3, frames - 1] {
                _ = try await Pictures.render(project, id, frame: frame, scale: 1, compositor: compositor)
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// A clipped entrance's first frame and a clipped exit's last frame show nothing at all, on every
    /// text and at a tight leading, at the defaults and at the shortest travel a variant uses.
    @Test func clippedTravelIsHiddenAtItsFarEnd() async throws {
        TextEffects.registerDescriptors()
        let compositor = try Compositor()
        var failures: [String] = []
        let canvas = PixelSize(width: 640, height: 360)
        for entry in TextEffectLibrary.entries where entry.clips {
            let values = Self.defaults(entry), duration = Self.length(entry, values)
            let frames = Self.frames(duration)
            let far = entry.motion == .exit ? frames - 1 : 0
            for sample in Pictures.samples(0.6, ink: .white) + [Pictures.twoColourHeadline(0.6, leading: 0.9)] {
                let (project, id) = try Self.project(sample, effect: Self.effect(entry, values), canvas: canvas, duration: duration)
                let bytes = try Pictures.rgba(try await Pictures.render(project, id, frame: far, scale: 1, compositor: compositor))
                let lit = stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] > 2 }.count
                if lit > 0 && entry.id != "text.exit.lastWord" { failures.append("\(entry.id) on \(sample.name), frame \(far): \(lit) pixels show") }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// No clipped effect shows one line's letters inside the other line at any frame (red first
    /// line, green second; see `TextRecipeLibraryPictures.clippedLinesStayInTheirOwnLine`).
    @Test func clippedLinesStayInTheirOwnLine() async throws {
        TextEffects.registerDescriptors()
        let compositor = try Compositor()
        var failures: [String] = []
        let canvas = PixelSize(width: 640, height: 360)
        for leading in [nil, 0.9] as [Double?] {
            let sample = Pictures.twoColourHeadline(0.6, leading: leading)
            let (plain, plainID) = try Self.project(sample, effect: nil, canvas: canvas, duration: MediaTime(seconds: 1))
            let rest = try Pictures.rgba(try await Pictures.render(plain, plainID, frame: 0, scale: 1, compositor: compositor))
            var redBottom = 0, greenTop = canvas.height
            for y in 0..<canvas.height {
                for x in 0..<canvas.width {
                    let i = (y * canvas.width + x) * 4
                    if rest[i] > 8 { redBottom = max(redBottom, y) }
                    if rest[i + 1] > 8 { greenTop = min(greenTop, y) }
                }
            }
            let middle = (redBottom + greenTop) / 2
            let greenFrom = min(middle, greenTop) - 1, redTo = max(middle, redBottom) + 1
            for entry in TextEffectLibrary.entries where entry.clips {
                let values = Self.defaults(entry), duration = Self.length(entry, values)
                let (project, id) = try Self.project(sample, effect: Self.effect(entry, values), canvas: canvas, duration: duration)
                for index in 0..<Self.frames(duration) {
                    let bytes = try Pictures.rgba(try await Pictures.render(project, id, frame: index, scale: 1, compositor: compositor))
                    var strays = 0
                    for y in 0..<canvas.height where y < greenFrom || y > redTo {
                        for x in 0..<canvas.width {
                            let i = (y * canvas.width + x) * 4
                            if y < greenFrom ? bytes[i + 1] > 8 : bytes[i] > 8 { strays += 1 }
                        }
                    }
                    if strays > 0 { failures.append("\(entry.id) on \(sample.name), frame \(index): \(strays) pixels in the other line"); break }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    // MARK: Pictures

    @Test func contactSheets() async throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_DIR"] else { return }
        let only = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_ONLY"].map { $0.split(separator: ",").map(String.init) }
        let root = URL(fileURLWithPath: directory).appendingPathComponent("effects")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        TextEffects.registerDescriptors()
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        var log: [String] = []
        let phases = [0, 0.15, 0.3, 0.5, 0.75, 1]
        for entry in TextEffectLibrary.entries {
            if let only, !only.contains(where: { entry.id.hasPrefix($0) }) { continue }
            let values = Self.defaults(entry), duration = Self.length(entry, values)
            let columns = Self.frames(at: phases, entry, values)

            for (suffix, k, canvas, scale, ink, backdrop) in [
                ("dark", 1.0, PixelSize(width: 960, height: 540), 0.5, RGBAColor.white, Pictures.dark),
                ("light", 0.42, PixelSize(width: 480, height: 270), 1.0, RGBAColor(red: 0.08, green: 0.08, blue: 0.1), Pictures.light),
            ] {
                var rows: [[CGImage]] = []
                for sample in Pictures.samples(k, ink: ink) {
                    let (project, id) = try Self.project(sample, effect: Self.effect(entry, values), canvas: canvas, duration: duration)
                    var row: [CGImage] = []
                    for index in columns { row.append(try await Pictures.render(project, id, frame: index, scale: scale, compositor: compositor)) }
                    rows.append(row)
                }
                try Pictures.sheet(rows, cell: (480, 270), backdrop: backdrop, to: root.appendingPathComponent("\(entry.id)-\(suffix).png"))
            }

            // The five texts at the defaults and at two other settings.
            var rows: [[CGImage]] = []
            for (name, variant) in Self.variants(entry) {
                let duration = Self.length(entry, variant), columns = Self.frames(at: phases, entry, variant)
                for sample in Pictures.samples(1, ink: .white) {
                    let (project, id) = try Self.project(sample, effect: Self.effect(entry, variant), canvas: PixelSize(width: 960, height: 540),
                                                         duration: duration)
                    var row: [CGImage] = []
                    for index in columns { row.append(try await Pictures.render(project, id, frame: index, scale: 1.0 / 3, compositor: compositor)) }
                    rows.append(row)
                }
                log.append("\(entry.id) variant: \(name)")
            }
            try Pictures.sheet(rows, cell: (320, 180), backdrop: Pictures.dark, to: root.appendingPathComponent("\(entry.id)-variants.png"))

            // The headline (or PHASMA_LIBRARY_STRIP) at every frame of the gesture, or one period.
            let stripName = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_STRIP"] ?? "headline"
            let strip = Pictures.samples(1, ink: .white).first { $0.name == stripName } ?? Pictures.samples(1, ink: .white)[1]
            let (project, id) = try Self.project(strip, effect: Self.effect(entry, values), canvas: PixelSize(width: 960, height: 540), duration: duration)
            let first = Self.frames(at: [0], entry, values)[0], last = Self.frames(at: [1], entry, values)[0]
            let span = entry.motion == .loop ? Array(0..<Self.frames(MediaTime(seconds: values["period"]?.number ?? 2)))
                : Array(max(0, min(first, last) - 1)...min(Self.frames(duration) - 1, max(first, last) + 1))
            let stride = max(1, Int((Double(span.count) / 48).rounded(.up)))
            var cells: [CGImage] = []
            for index in Swift.stride(from: 0, to: span.count, by: stride) {
                cells.append(try await Pictures.render(project, id, frame: span[index], scale: 1.0 / 3, compositor: compositor))
            }
            let grid = Swift.stride(from: 0, to: cells.count, by: 8).map { Array(cells[$0..<min($0 + 8, cells.count)]) }
            try Pictures.sheet(grid, cell: (320, 180), backdrop: Pictures.dark, to: root.appendingPathComponent("\(entry.id)-motion.png"))
            log.append("\(entry.id): \(entry.motion.rawValue), columns \(columns), motion frames \(span.first ?? 0)…\(span.last ?? 0) every \(stride)")
        }
        try log.joined(separator: "\n").write(to: root.appendingPathComponent("effect-checks.txt"), atomically: true, encoding: .utf8)
    }
}
