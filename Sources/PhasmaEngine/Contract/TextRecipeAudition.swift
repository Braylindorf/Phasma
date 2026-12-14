// OWNER: lead (contract). The signatures and their documented meaning are fixed; the Audition
// workstream (G1) owns the bodies and may add files beside this one in `PhasmaEngine/Audition/`.
import Foundation
import PhasmaCore
import PhasmaEval

/// Small moving previews of text recipes for the browser, drawn by the real engine.
///
/// A preview is its own tiny project: one composition of `size` at `TextRecipeAudition.frameRate`,
/// `recipe.previewDuration` long, holding one text layer with a copy of `document` (its style runs
/// and box included), scaled and centred to fit with a margin, with the recipe applied through
/// `Composition.applyTextRecipe`. It never touches the open project, its playhead or its caches' keys.
///
/// Rules (AGENTS.md): frames are rendered at utility QoS and never ahead of an interactive frame
/// (they wait behind the engine's interactive render gate); nothing is rendered unless asked; cached
/// frames are kept by the frame plan's content key within `byteBudget`, counted in the engine's
/// memory ledger, and dropped first under memory pressure; cancelling (`context.isCancelled`, or the
/// surrounding task) abandons queued work and never delivers a stale frame.
public final class TextRecipeAudition: @unchecked Sendable {
    /// Previews play at 15 frames per second.
    public static let frameRate = FrameRate(15)
    /// 256 × 144.
    public static let defaultSize = PixelSize(width: 256, height: 144)
    /// What the text is when no text layer is selected.
    public static let sampleDocument = TextDocument(text: "Hello, Phasma", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

    let services: EngineServices
    private let lock = NSLock()
    private var cache = AuditionCache()
    let queue = AuditionQueue()
    private let ledgerID = UUID()
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
    private let renderOverride: (@Sendable (FramePlan) async throws -> VideoFrame)?
    private var renderStarts = 0
    private var renderCompletions = 0
    private var inFlightRenders = 0
    private var maxConcurrentRenders = 0

    public convenience init(services: EngineServices) {
        self.init(services: services, render: nil)
    }

    init(services: EngineServices, render: (@Sendable (FramePlan) async throws -> VideoFrame)?) {
        self.services = services
        self.renderOverride = render
        pressure.setEventHandler { [weak self] in
            self?.handleMemoryPressure()
        }
        pressure.resume()
        services.cacheLedger.attachAudition(ledgerID, audition: self)
    }

    deinit {
        services.cacheLedger.detachAudition(ledgerID)
        pressure.cancel()
    }

    /// The most the cached preview frames may hold, in bytes. Setting it lower evicts.
    public var byteBudget: Int {
        get { lock.withLock { cache.budget } }
        set {
            let released = lock.withLock { cache.setBudget(newValue) }
            withExtendedLifetime(released) {}
        }
    }

    /// Bytes of preview frames held now (for the memory ledger and the tests).
    public var bytesInUse: Int { lock.withLock { cache.bytes } }

    var renderCount: Int { lock.withLock { renderStarts } }
    var completedRenderCount: Int { lock.withLock { renderCompletions } }
    var peakConcurrentRenders: Int { lock.withLock { maxConcurrentRenders } }
    var cacheEvictionCount: Int { lock.withLock { cache.evictions } }

    /// The preview project for a recipe: see the type's description. Pure; safe from any thread.
    public static func project(for recipe: TextRecipe, document: TextDocument, size: PixelSize = defaultSize) throws -> (project: Project, compositionID: UUID) {
        try buildProject(for: recipe, document: document, size: size)
    }

    /// One preview frame at `time` (0 ..< `recipe.previewDuration`, floored to a preview frame).
    /// Throws `CancellationError` when cancelled before the frame is ready.
    public func frame(_ recipe: TextRecipe, document: TextDocument, at time: MediaTime, size: PixelSize = defaultSize,
                      context: WorkContext = WorkContext()) async throws -> VideoFrame {
        try Task.checkCancellation()
        try context.checkCancelled()

        let work = Task.detached(priority: .utility) { [self] () throws -> VideoFrame in
            try Task.checkCancellation()
            try context.checkCancelled()

            let prepared = try preparedProject(for: recipe, document: document, size: size)
            let snappedTime = Self.snap(time, duration: prepared.duration, rate: Self.frameRate)
            let request = RenderRequest(time: snappedTime, scale: 1, intent: .preview, allowsMotionBlur: false)
            guard let plan = prepared.evaluator.plan(prepared.compositionID, request) else {
                throw PhasmaError("The text recipe preview could not be planned.")
            }
            return try await renderPlanned(plan, at: snappedTime, context: context)
        }

        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    // MARK: Round 5B — previews of effects (lead's contract; the Audition workstream writes the bodies)

    /// Effect previews play at 30 frames per second, at the pixel size the browser shows them.
    public static let effectFrameRate = FrameRate(30)
    /// How long an effect's preview is: long enough for an entrance to arrive and hold, an exit to
    /// hold and leave, a loop to go round.
    public static let effectPreviewDuration = MediaTime(seconds: 2)

    /// The preview project for an effect from `EffectCatalog`, by its type id: one composition of
    /// `size` at `effectFrameRate`, `effectPreviewDuration` long, with one text layer holding a copy
    /// of `document`, scaled and centred to fit with a margin, and one instance of the effect at its
    /// defaults. A text effect (`EffectKind.text`) animates the layer; a picture effect (the Energy
    /// effect) is applied to it. Pure; safe from any thread. Throws when the id isn't registered.
    public static func project(forEffect typeID: String, document: TextDocument, size: PixelSize = defaultSize) throws -> (project: Project, compositionID: UUID) {
        try buildProject(forEffect: typeID, document: document, size: size)
    }

    /// One preview frame of an effect at `time` (0 ..< `effectPreviewDuration`, floored to a preview
    /// frame), under the same rules as `frame(_:document:at:size:context:)`: utility QoS, behind the
    /// interactive render gate, cached by content key within `byteBudget`, never delivered stale.
    public func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize = defaultSize,
                      context: WorkContext = WorkContext()) async throws -> VideoFrame {
        try Task.checkCancellation()
        try context.checkCancelled()
        guard let descriptor = EffectCatalog.descriptor(for: typeID) else {
            throw PhasmaError("The effect “\(typeID)” is not registered.")
        }

        let work = Task.detached(priority: .utility) { [self] () throws -> VideoFrame in
            try Task.checkCancellation()
            try context.checkCancelled()

            let prepared = try preparedProject(forEffect: typeID, descriptor: descriptor, document: document, size: size)
            let snappedTime = Self.snap(time, duration: prepared.duration, rate: Self.effectFrameRate)
            let request = RenderRequest(time: snappedTime, scale: 1, intent: .preview, allowsMotionBlur: false)
            guard let plan = prepared.evaluator.plan(prepared.compositionID, request) else {
                throw PhasmaError("The effect preview could not be planned.")
            }
            return try await renderPlanned(plan, at: snappedTime, context: context)
        }

        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// The still shown for an effect before it plays: the frame, among a few spread over the
    /// preview, with the most telling picture for this text (neither empty nor the text at rest
    /// when the effect offers anything else).
    public func poster(effect typeID: String, document: TextDocument, size: PixelSize = defaultSize,
                       context: WorkContext = WorkContext()) async throws -> VideoFrame {
        try await selectEffectPoster(typeID: typeID, document: document, size: size, context: context)
    }

    /// The still shown for a recipe before it plays: the frame at `recipe.posterPhase`.
    public func poster(_ recipe: TextRecipe, document: TextDocument, size: PixelSize = defaultSize,
                       context: WorkContext = WorkContext()) async throws -> VideoFrame {
        try await frame(recipe, document: document, at: recipe.previewDuration.scaled(by: min(max(recipe.posterPhase, 0), 1)), size: size, context: context)
    }

    /// Drops every cached preview frame.
    public func purge() {
        let released = lock.withLock { cache.purge() }
        withExtendedLifetime(released) {}
    }

    func handleMemoryPressure() {
        purge()
    }

    func renderPlanned(_ plan: FramePlan, at snappedTime: MediaTime, context: WorkContext) async throws -> VideoFrame {
        try Task.checkCancellation()
        try context.checkCancelled()

        if let hit = cachedFrame(for: plan.key, at: snappedTime) {
            return hit
        }

        try await queue.acquire(context: context)
        defer { queue.release() }

        try Task.checkCancellation()
        try context.checkCancelled()

        if let hit = cachedFrame(for: plan.key, at: snappedTime) {
            return hit
        }

        let rendered: VideoFrame = try await services.renderGate.run(urgency: .utility) { [self] in
            try Task.checkCancellation()
            try context.checkCancelled()
            lock.withLock {
                renderStarts += 1
                inFlightRenders += 1
                maxConcurrentRenders = max(maxConcurrentRenders, inFlightRenders)
            }
            defer {
                lock.withLock {
                    inFlightRenders -= 1
                    renderCompletions += 1
                }
            }
            if let renderOverride {
                return try await renderOverride(plan)
            }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }

        try Task.checkCancellation()
        try context.checkCancelled()

        let released = lock.withLock { cache.insert(rendered, key: plan.key) }
        withExtendedLifetime(released) {}
        return VideoFrame(pixelBuffer: rendered.pixelBuffer, time: snappedTime, color: rendered.color,
                          rotationDegrees: rendered.rotationDegrees)
    }

    func cachedFrame(for key: ContentKey, at time: MediaTime) -> VideoFrame? {
        guard let hit = lock.withLock({ cache.hit(key) }) else { return nil }
        return VideoFrame(pixelBuffer: hit.pixelBuffer, time: time, color: hit.color, rotationDegrees: hit.rotationDegrees)
    }

    func cachedPosterChoice(for key: AuditionPosterKey) -> AuditionPosterChoice? {
        lock.withLock { cache.posterChoice(for: key) }
    }

    func storePosterChoice(_ choice: AuditionPosterChoice, for key: AuditionPosterKey) {
        lock.withLock { cache.storePosterChoice(choice, for: key) }
    }

    func cacheFrame(_ frame: VideoFrame, key: ContentKey) {
        let released = lock.withLock { cache.insert(frame, key: key) }
        withExtendedLifetime(released) {}
    }

    private func preparedProject(for recipe: TextRecipe, document: TextDocument, size: PixelSize) throws -> PreparedAuditionProject {
        let key = AuditionProjectKey(kind: .recipe(recipe), document: document, size: size)
        if let cached = lock.withLock({ cache.project(for: key) }) {
            return cached
        }
        let (project, compID) = try Self.buildProject(for: recipe, document: document, size: size)
        let duration = project.composition(compID)?.duration ?? max(recipe.previewDuration, Self.frameRate.frameDuration)
        let prepared = PreparedAuditionProject(project: project, compositionID: compID, evaluator: Evaluator(project: project), duration: duration)
        lock.withLock { cache.storeProject(prepared, for: key) }
        return prepared
    }

    func preparedProject(forEffect typeID: String, descriptor: EffectDescriptor, document: TextDocument, size: PixelSize) throws -> PreparedAuditionProject {
        let key = AuditionProjectKey(kind: .effect(descriptor), document: document, size: size)
        if let cached = lock.withLock({ cache.project(for: key) }) {
            return cached
        }
        let (project, compID) = try Self.buildProject(forEffect: typeID, document: document, size: size)
        let duration = project.composition(compID)?.duration ?? max(Self.effectPreviewDuration, Self.effectFrameRate.frameDuration)
        let prepared = PreparedAuditionProject(project: project, compositionID: compID, evaluator: Evaluator(project: project), duration: duration)
        lock.withLock { cache.storeProject(prepared, for: key) }
        return prepared
    }

    func preparedRestProject(document: TextDocument, size: PixelSize) throws -> PreparedAuditionProject {
        let key = AuditionProjectKey(kind: .rest, document: document, size: size)
        if let cached = lock.withLock({ cache.project(for: key) }) {
            return cached
        }
        let (project, compID) = try Self.buildRestProject(document: document, size: size)
        let duration = project.composition(compID)?.duration ?? max(Self.effectPreviewDuration, Self.effectFrameRate.frameDuration)
        let prepared = PreparedAuditionProject(project: project, compositionID: compID, evaluator: Evaluator(project: project), duration: duration)
        lock.withLock { cache.storeProject(prepared, for: key) }
        return prepared
    }
}
