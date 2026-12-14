// OWNER: Library workstream (O1). Looking at the built-in text animations with the real engine: every
// recipe applied to four texts at two sizes, over dark and over light, through the evaluator, the
// vector text engine and the Metal compositor, written as PNG contact sheets to look at.
//
// Run: PHASMA_LIBRARY_DIR=<dir> [PHASMA_LIBRARY_ONLY=<id prefix>,<id prefix>] \
//      timeout 900 swift test -j 2 --filter TextRecipeLibraryPictures
//
// Per recipe it writes `<id>-dark.png` (large type over dark: rows are the one word, the two-line
// headline, the paragraph in a box and the mixed-script styled line; columns are the first frame,
// 12%, the poster, 50%, 80% and the last frame, the poster outlined), `<id>-light.png` (the same at
// small sizes over light), and `<id>-motion.png` (the headline at every frame, or every second
// frame of a long preview, to step through at speed). `checks.txt` records, for each recipe and
// text, how far the rest frame (an entrance's last, an exit's first) is from the plain text.
// Without the variable the suite still checks that every recipe's rest pose is the plain text and
// that every effect a recipe names is registered.
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaRender
import PhasmaTestSupport

@Suite(.serialized)
struct TextRecipeLibraryPictures {
    struct Sample {
        let name: String
        let document: TextDocument
        let lines: Int
    }

    static let dark = RGBAColor(red: 0.067, green: 0.071, blue: 0.086)
    static let light = RGBAColor(red: 0.945, green: 0.937, blue: 0.918)

    /// The four texts at a size factor (1 = large, about 0.42 = small).
    static func samples(_ k: Double, ink: RGBAColor) -> [Sample] {
        func style(_ font: String, _ size: Double) -> TextStyle { TextStyle(fontName: font, fontSize: (size * k).rounded(), fillColor: ink) }
        let word = TextDocument(text: "Horizon", style: style("AvenirNext-Bold", 150), justification: .center)
        let headline = TextDocument(text: "The quiet hour\nbefore dawn", style: style("AvenirNext-DemiBold", 72), justification: .center)
        let paragraph = TextDocument(text: "Every frame is a decision: what to show, what to hold back, and when to let the type breathe.",
                                     style: style("Palatino-Roman", 38), justification: .left, boxSize: Vec2(840 * k, 140 * k))
        let mixedText = "Nachtmarkt 夜市 · Café"
        let ns = mixedText as NSString
        let cjk = ns.range(of: "夜市"), cafe = ns.range(of: "Café")
        var accent = style("HiraginoSans-W6", 84)
        accent.fillColor = RGBAColor(red: 1, green: 0.72, blue: 0.3)
        let mixed = TextDocument(text: mixedText, style: style("AvenirNext-Medium", 76),
                                 runs: [TextStyleRun(location: cjk.location, length: cjk.length, style: accent),
                                        TextStyleRun(location: cafe.location, length: cafe.length, style: style("Palatino-Italic", 80))],
                                 justification: .center)
        // Punctuation that touches a word, a dash standing alone and a hyphenated word: each should
        // arrive or leave with its word.
        let punctuated = TextDocument(text: "Dawn, at last —\npre-dawn.", style: style("AvenirNext-DemiBold", 72), justification: .center)
        return [Sample(name: "word", document: word, lines: 1), Sample(name: "headline", document: headline, lines: 2),
                Sample(name: "paragraph", document: paragraph, lines: 2), Sample(name: "mixed", document: mixed, lines: 1),
                Sample(name: "punctuated", document: punctuated, lines: 2)]
    }

    /// The headline with its first line in red and its second in green, at the font's own leading
    /// or a tight one: which line a pixel belongs to can be read from its colour.
    static func twoColourHeadline(_ k: Double, leading: Double? = nil) -> Sample {
        let size = (72 * k).rounded()
        let text = "The quiet hour\nbefore dawn"
        let second = (text as NSString).range(of: "before dawn")
        let red = TextStyle(fontName: "AvenirNext-DemiBold", fontSize: size, fillColor: RGBAColor(red: 1, green: 0, blue: 0), leading: leading.map { $0 * size })
        var green = red
        green.fillColor = RGBAColor(red: 0, green: 1, blue: 0)
        let document = TextDocument(text: text, style: red, runs: [TextStyleRun(location: second.location, length: second.length, style: green)],
                                    justification: .center)
        return Sample(name: leading == nil ? "two-colour headline" : "two-colour headline, leading \(leading!)", document: document, lines: 2)
    }

    /// True when a recipe clips some animator to its line.
    static func clips(_ recipe: TextRecipe) -> Bool { recipe.animators.contains { $0.clipID == TextAnimatorClip.originalLine } }

    /// True when a recipe animates spacing (tracking or line spacing).
    static func animatesSpacing(_ recipe: TextRecipe) -> Bool {
        recipe.animators.contains { $0.properties["tracking"] != nil || $0.properties["lineSpacing"] != nil }
    }

    /// RGBA bytes of an image, premultiplied, top row first.
    static func rgba(_ image: CGImage) throws -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    /// A composition with one text layer, centred, the recipe applied (or not).
    static func project(_ sample: Sample, recipe: TextRecipe?, canvas: PixelSize, duration: MediaTime) throws -> (Project, UUID) {
        var comp = Composition(name: sample.name, size: canvas, frameRate: .fps30, duration: duration)
        let size = sample.document.style.fontSize
        let center = Vec2(Double(canvas.width) / 2, Double(canvas.height) / 2)
        let position: Vec2
        if let box = sample.document.boxSize {
            position = Vec2(center.x - box.x / 2, center.y - box.y / 2)
        } else {
            let leading = size * 1.2
            position = Vec2(center.x, center.y + size * 0.35 - Double(sample.lines - 1) * leading / 2)
        }
        let layer = Layer.text(sample.document, name: sample.name, position: position, in: comp)
        comp.layers = [layer]
        if let recipe { try comp.applyTextRecipe(recipe, to: layer.id, at: .zero) }
        var project = Project(name: sample.name)
        project.compositions = [comp]
        return (project, comp.id)
    }

    static func image(_ frame: VideoFrame) throws -> CGImage {
        try #require(PixelBuffers.cgImage(from: try ContractSupport.bgra(frame)))
    }

    static func render(_ project: Project, _ id: UUID, frame index: Int, scale: Double, compositor: Compositor) async throws -> CGImage {
        let evaluator = Evaluator(project: project)
        let time = FrameRate.fps30.time(ofFrame: index)
        let plan = try #require(evaluator.plan(id, RenderRequest(time: time, scale: scale, allowsMotionBlur: false)))
        return try image(try await compositor.render(plan, sources: SourceFrames()))
    }

    static func sheet(_ cells: [[CGImage]], cell: (Int, Int), backdrop: RGBAColor, highlight: Int? = nil, to url: URL) throws {
        let rows = cells.count, columns = cells.map(\.count).max() ?? 0
        let gap = 4
        let width = columns * cell.0 + (columns + 1) * gap, height = rows * cell.1 + (rows + 1) * gap
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (r, row) in cells.enumerated() {
            for (c, image) in row.enumerated() {
                let rect = CGRect(x: gap + c * (cell.0 + gap), y: height - (r + 1) * (cell.1 + gap), width: cell.0, height: cell.1)
                if c == highlight {
                    context.setFillColor(red: 1, green: 0.35, blue: 0.2, alpha: 1)
                    context.fill(rect.insetBy(dx: -3, dy: -3))
                }
                context.setFillColor(red: backdrop.red, green: backdrop.green, blue: backdrop.blue, alpha: 1)
                context.fill(rect)
                context.draw(image, in: rect)
            }
        }
        let output = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, output, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// The browser's poster of a recipe at a phase: the audition project's frame, as the browser takes it.
    static func poster(_ recipe: TextRecipe, document: TextDocument, phase: Double, compositor: Compositor) async throws -> CGImage {
        let (project, id) = try TextRecipeAudition.project(for: recipe, document: document, size: PixelSize(width: 384, height: 216))
        let rate = TextRecipeAudition.frameRate
        let duration = project.composition(id)?.duration ?? recipe.previewDuration
        let time = rate.floor(MediaTime(ticks: Int64(Double(duration.ticks - 1) * phase)))
        let plan = try #require(Evaluator(project: project).plan(id, RenderRequest(time: time, scale: 1, allowsMotionBlur: false)))
        return try image(try await compositor.render(plan, sources: SourceFrames()))
    }

    /// Pixels that differ by more than 2 of 255 in any channel, and the largest difference.
    static func difference(_ a: CGImage, _ b: CGImage) throws -> (count: Int, largest: Int) {
        func bytes(_ image: CGImage) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                                                 bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return data
        }
        let x = try bytes(a), y = try bytes(b)
        guard x.count == y.count else { return (Int.max, 255) }
        var count = 0, largest = 0
        for i in stride(from: 0, to: x.count, by: 4) {
            var worst = 0
            for c in 0..<4 { worst = max(worst, abs(Int(x[i + c]) - Int(y[i + c]))) }
            if worst > 2 { count += 1 }
            largest = max(largest, worst)
        }
        return (count, largest)
    }

    /// The frame that should be the plain text: an entrance's last, an exit's first. Nil for looks and loops.
    static func restFrame(_ recipe: TextRecipe, frames: Int) -> Int? {
        if recipe.tags.contains("look") || recipe.tags.contains("loop") { return nil }
        return recipe.familyID == "exit" || recipe.tags.contains("exit") ? 0 : frames - 1
    }

    @Test func everyRecipeRestsOnThePlainText() async throws {
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        var failures: [String] = []
        for recipe in TextRecipeCatalog.all {
            let frames = max(Int((Double(recipe.previewDuration.ticks) / Double(FrameRate.fps30.frameDuration.ticks)).rounded()), 1)
            guard let rest = Self.restFrame(recipe, frames: frames) else { continue }
            for sample in Self.samples(0.6, ink: .white) {
                let (plain, plainID) = try Self.project(sample, recipe: nil, canvas: PixelSize(width: 640, height: 360), duration: recipe.previewDuration)
                let (animated, id) = try Self.project(sample, recipe: recipe, canvas: PixelSize(width: 640, height: 360), duration: recipe.previewDuration)
                let a = try await Self.render(plain, plainID, frame: rest, scale: 1, compositor: compositor)
                let b = try await Self.render(animated, id, frame: rest, scale: 1, compositor: compositor)
                let d = try Self.difference(a, b)
                if d.count > 0 { failures.append("\(recipe.id) on \(sample.name): \(d.count) pixels differ, up to \(d.largest)") }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func everyEffectARecipeNamesIsRegistered() throws {
        LayerEffects.registerDescriptors()
        for recipe in TextRecipeCatalog.all {
            for effect in recipe.effects {
                let descriptor = EffectCatalog.descriptor(for: effect.typeID)
                #expect(descriptor != nil, "\(recipe.id) names \(effect.typeID)")
                if let descriptor {
                    for key in effect.params.keys {
                        #expect(descriptor.parameters.contains { $0.id == key }, "\(recipe.id): \(effect.typeID) has a parameter \(key)")
                    }
                }
            }
        }
    }

    /// A clipped entrance's first frame and a clipped exit's last frame show nothing at all: no letter
    /// tips inside the line before the motion starts or after it ends. On every text, at the font's
    /// own leading and at a tight one.
    @Test func clippedTravelIsHiddenAtItsFarEnd() async throws {
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        var failures: [String] = []
        for recipe in TextRecipeCatalog.all where Self.clips(recipe) {
            let frames = max(Int((Double(recipe.previewDuration.ticks) / Double(FrameRate.fps30.frameDuration.ticks)).rounded()), 1)
            let exit = recipe.familyID == "exit" || recipe.tags.contains("exit")
            let far = exit ? frames - 1 : 0
            for sample in Self.samples(0.6, ink: .white) + [Self.twoColourHeadline(0.6, leading: 0.9)] {
                let (project, id) = try Self.project(sample, recipe: recipe, canvas: PixelSize(width: 640, height: 360), duration: recipe.previewDuration)
                let bytes = try Self.rgba(try await Self.render(project, id, frame: far, scale: 1, compositor: compositor))
                let lit = stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] > 2 }.count
                if lit > 0 { failures.append("\(recipe.id) on \(sample.name), frame \(far): \(lit) pixels show") }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// A clipped recipe never shows one line's letters inside the other line, at any frame: the
    /// first line is red and the second green, and no green pixel may sit above the midpoint between
    /// the two lines' ink at rest, nor a red one below it (or beyond a line's own ink at rest, where
    /// tight leading makes the ink overlap). At the font's own leading and at 90%.
    @Test func clippedLinesStayInTheirOwnLine() async throws {
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        var failures: [String] = []
        let canvas = PixelSize(width: 640, height: 360)
        for leading in [nil, 0.9] as [Double?] {
            let sample = Self.twoColourHeadline(0.6, leading: leading)
            let (plain, plainID) = try Self.project(sample, recipe: nil, canvas: canvas, duration: MediaTime(seconds: 1))
            let rest = try Self.rgba(try await Self.render(plain, plainID, frame: 0, scale: 1, compositor: compositor))
            var redBottom = 0, greenTop = canvas.height
            for y in 0..<canvas.height {
                for x in 0..<canvas.width {
                    let i = (y * canvas.width + x) * 4
                    if rest[i] > 8 { redBottom = max(redBottom, y) }
                    if rest[i + 1] > 8 { greenTop = min(greenTop, y) }
                }
            }
            // The clip stops at the midpoint between the lines' ink, but never cuts into a line's own
            // ink: with tight leading the ink overlaps and each line keeps its own.
            let middle = (redBottom + greenTop) / 2
            let greenFrom = min(middle, greenTop) - 1, redTo = max(middle, redBottom) + 1
            for recipe in TextRecipeCatalog.all where Self.clips(recipe) {
                let frames = max(Int((Double(recipe.previewDuration.ticks) / Double(FrameRate.fps30.frameDuration.ticks)).rounded()), 1)
                let (project, id) = try Self.project(sample, recipe: recipe, canvas: canvas, duration: recipe.previewDuration)
                for index in 0..<frames {
                    let bytes = try Self.rgba(try await Self.render(project, id, frame: index, scale: 1, compositor: compositor))
                    var strays = 0
                    for y in 0..<canvas.height where y < greenFrom || y > redTo {
                        for x in 0..<canvas.width {
                            let i = (y * canvas.width + x) * 4
                            if y < greenFrom ? bytes[i + 1] > 8 : bytes[i] > 8 { strays += 1 }
                        }
                    }
                    if strays > 0 { failures.append("\(recipe.id) on \(sample.name), frame \(index): \(strays) pixels in the other line"); break }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }


    @Test func contactSheets() async throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_DIR"] else { return }
        let only = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_ONLY"].map { $0.split(separator: ",").map(String.init) }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        var log: [String] = []
        for recipe in TextRecipeCatalog.all {
            if let only, !only.contains(where: { recipe.id.hasPrefix($0) }) { continue }
            let frames = max(Int((Double(recipe.previewDuration.ticks) / Double(FrameRate.fps30.frameDuration.ticks)).rounded()), 1)
            func frame(_ phase: Double) -> Int { min(max(Int((phase * Double(frames - 1)).rounded()), 0), frames - 1) }
            var columns = [0, frame(0.12), frame(recipe.posterPhase), frame(0.5), frame(0.8), frames - 1]
            columns = Array(Set(columns)).sorted()
            let poster = columns.firstIndex(of: frame(recipe.posterPhase))

            // Large over dark, small over light.
            for (suffix, k, canvas, scale, ink, backdrop) in [
                ("dark", 1.0, PixelSize(width: 960, height: 540), 0.5, RGBAColor.white, Self.dark),
                ("light", 0.42, PixelSize(width: 480, height: 270), 1.0, RGBAColor(red: 0.08, green: 0.08, blue: 0.1), Self.light),
            ] {
                var rows: [[CGImage]] = []
                for sample in Self.samples(k, ink: ink) {
                    let (project, id) = try Self.project(sample, recipe: recipe, canvas: canvas, duration: recipe.previewDuration)
                    let issues = project.validate().filter { $0.severity == .error }
                    #expect(issues.isEmpty, "\(recipe.id) on \(sample.name): \(issues.map(\.message))")
                    var row: [CGImage] = []
                    for index in columns { row.append(try await Self.render(project, id, frame: index, scale: scale, compositor: compositor)) }
                    rows.append(row)
                    if suffix == "dark", let rest = Self.restFrame(recipe, frames: frames) {
                        let (plain, plainID) = try Self.project(sample, recipe: nil, canvas: canvas, duration: recipe.previewDuration)
                        let a = try await Self.render(plain, plainID, frame: rest, scale: scale, compositor: compositor)
                        let b = try await Self.render(project, id, frame: rest, scale: scale, compositor: compositor)
                        let d = try Self.difference(a, b)
                        log.append("\(recipe.id) \(sample.name) rest frame \(rest): \(d.count) pixels differ (largest \(d.largest))")
                    }
                }
                try Self.sheet(rows, cell: (480, 270), backdrop: backdrop, highlight: poster,
                               to: root.appendingPathComponent("\(recipe.id)-\(suffix).png"))
            }

            // The headline (or PHASMA_LIBRARY_STRIP: word, paragraph, mixed) at speed.
            let stripName = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_STRIP"] ?? "headline"
            let headline = Self.samples(1, ink: .white).first { $0.name == stripName } ?? Self.samples(1, ink: .white)[1]
            let (project, id) = try Self.project(headline, recipe: recipe, canvas: PixelSize(width: 960, height: 540), duration: recipe.previewDuration)
            let stride = max(1, Int((Double(frames) / 48).rounded(.up)))
            var cells: [CGImage] = []
            for index in Swift.stride(from: 0, to: frames, by: stride) {
                cells.append(try await Self.render(project, id, frame: index, scale: 1.0 / 3, compositor: compositor))
            }
            let grid = Swift.stride(from: 0, to: cells.count, by: 8).map { Array(cells[$0..<min($0 + 8, cells.count)]) }
            try Self.sheet(grid, cell: (320, 180), backdrop: Self.dark, to: root.appendingPathComponent("\(recipe.id)-motion.png"))

            // Spacing recipes: the headline set left, centred and right, each with a guide at its
            // alignment edge, at the first frame, 12%, 25%, 50%, 75% and the last frame.
            if Self.animatesSpacing(recipe) {
                var rows: [[CGImage]] = []
                for justification in [TextJustification.left, .center, .right] {
                    var document = Self.samples(1, ink: .white)[1].document
                    document.justification = justification
                    let edge: Double = justification == .left ? 240 : justification == .right ? 720 : 480
                    var comp = Composition(name: "align", size: PixelSize(width: 960, height: 540), frameRate: .fps30, duration: recipe.previewDuration)
                    let size = document.style.fontSize
                    let layer = Layer.text(document, position: Vec2(edge, 270 + size * 0.35 - size * 1.2 / 2), in: comp)
                    let guide = Layer.solid(name: "Guide", color: RGBAColor(red: 1, green: 0.35, blue: 0.2), size: PixelSize(width: 2, height: 540), in: comp)
                    comp.layers = [layer]
                    try comp.applyTextRecipe(recipe, to: layer.id, at: .zero)
                    var guideLayer = guide
                    guideLayer.transform.position = .vec2(edge, 270, spatial: true)
                    comp.layers.append(guideLayer)
                    var project = Project(name: "align")
                    project.compositions = [comp]
                    let id = comp.id
                    var row: [CGImage] = []
                    for phase in [0, 0.12, 0.25, 0.5, 0.75, 1] {
                        row.append(try await Self.render(project, id, frame: frame(phase), scale: 0.5, compositor: compositor))
                    }
                    rows.append(row)
                }
                try Self.sheet(rows, cell: (480, 270), backdrop: Self.dark, to: root.appendingPathComponent("\(recipe.id)-align.png"))
            }
            log.append("\(recipe.id): \(frames) frames, motion sheet every \(stride) frame(s), columns \(columns)")

            // PHASMA_LIBRARY_POSTERSCAN: the browser's poster (the audition project) of the headline
            // and of the sample word at phases 0.04 … 0.94, to choose `posterPhase` by eye.
            if ProcessInfo.processInfo.environment["PHASMA_LIBRARY_POSTERSCAN"] != nil {
                var rows: [[CGImage]] = []
                for document in [TextDocument(text: "The quiet hour\nbefore dawn", style: TextStyle(fontName: "AvenirNext-DemiBold", fontSize: 72),
                                              justification: .center), TextRecipeAudition.sampleDocument] {
                    var row: [CGImage] = []
                    for phase in Swift.stride(from: 0.04, through: 0.95, by: 0.06) {
                        row.append(try await Self.poster(recipe, document: document, phase: phase, compositor: compositor))
                    }
                    rows.append(row)
                }
                try Self.sheet(rows, cell: (192, 108), backdrop: Self.dark, to: root.appendingPathComponent("\(recipe.id)-posters.png"))
            }
        }
        try log.joined(separator: "\n").write(to: root.appendingPathComponent("checks.txt"), atomically: true, encoding: .utf8)

        // The browser's posters: the audition project (the browser's own framing and clock) at each
        // recipe's poster phase, a row per family, over dark and over light.
        // The headline, and the browser's own sample word (what a person sees with no text selected).
        for (suffix, ink, backdrop, text) in [("dark", RGBAColor.white, Self.dark, "headline"),
                                              ("light", RGBAColor(red: 0.08, green: 0.08, blue: 0.1), Self.light, "headline"),
                                              ("word-dark", RGBAColor.white, Self.dark, "word"),
                                              ("word-light", RGBAColor(red: 0.08, green: 0.08, blue: 0.1), Self.light, "word")] {
            var rows: [[CGImage]] = []
            for family in TextRecipeCatalog.families {
                var row: [CGImage] = []
                for recipe in TextRecipeCatalog.recipes(inFamily: family.id) {
                    var document = TextDocument(text: "The quiet hour\nbefore dawn", style: TextStyle(fontName: "AvenirNext-DemiBold", fontSize: 72, fillColor: ink),
                                                justification: .center)
                    if text == "word" {
                        document = TextRecipeAudition.sampleDocument
                        document.style.fillColor = ink
                    }
                    row.append(try await Self.poster(recipe, document: document, phase: recipe.posterPhase, compositor: compositor))
                }
                rows.append(row)
            }
            try Self.sheet(rows, cell: (384, 216), backdrop: backdrop, to: root.appendingPathComponent("posters-\(suffix).png"))
        }
    }
}
