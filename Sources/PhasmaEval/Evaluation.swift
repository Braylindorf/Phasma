import Dispatch
import Foundation
import PhasmaCore
import PhasmaExpressions

/// Indexes contain positions only, so a property edit can reuse them without retaining old layers.
struct ProjectIndex: Sendable {
    let compositions: [UUID: Composition]
    let assets: [UUID: MediaAsset]
    private let layerIndices: [UUID: [UUID: Int]]
    private static let shared = SharedLookup<[UUID], [UUID: Int]>(capacity: 256)

    init(_ project: Project) {
        compositions = Dictionary(project.compositions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        assets = Dictionary(project.assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        layerIndices = compositions.mapValues { composition in
            let ids = composition.layers.map(\.id)
            return Self.shared.get(ids) {
                Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            }
        }
    }

    func position(_ id: UUID, in composition: Composition) -> Int? {
        layerIndices[composition.id]?[id]
    }

    func layer(_ id: UUID, in composition: Composition) -> Layer? {
        position(id, in: composition).map { composition.layers[$0] }
    }
}

/// Shared immutable values with short locked lookups. Miss work and releases happen outside the lock.
final class SharedLookup<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private struct Entry {
        var value: Value
        var lastUse: UInt64
        var bytes: Int
    }

    private let lock = NSLock()
    private let capacity: Int
    private let budget: Int
    private let cost: @Sendable (Value) -> Int
    private var values: [Key: Entry] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0

    init(capacity: Int, budget: Int = .max, cost: @escaping @Sendable (Value) -> Int = { _ in 1 }) {
        self.capacity = capacity
        self.budget = budget
        self.cost = cost
    }

    private func lookup(_ key: Key) -> Entry? {
        guard let existing = values[key] else { return nil }
        clock &+= 1
        values[key]?.lastUse = clock
        return existing
    }

    func get<Failure: Error>(_ key: Key, make: () throws(Failure) -> Value) throws(Failure) -> Value {
        if let existing = lock.withLock({ lookup(key) }) { return existing.value }
        let value = try make()
        let size = cost(value)
        guard size <= budget else { return value }

        var evicted: [Entry] = []
        let result = lock.withLock {
            if let existing = lookup(key) { return existing.value }
            if values.count >= capacity || bytes > budget - size {
                // Drop a batch of the least recently used entries to amortize the sort.
                let target = capacity * 3 / 4
                for oldest in values.keys.sorted(by: { (values[$0]?.lastUse ?? 0) < (values[$1]?.lastUse ?? 0) }) {
                    guard values.count > target || bytes > budget - size else { break }
                    if let removed = values.removeValue(forKey: oldest) {
                        bytes -= removed.bytes
                        evicted.append(removed)
                    }
                }
            }
            clock &+= 1
            values[key] = Entry(value: value, lastUse: clock, bytes: size)
            bytes += size
            return value
        }
        withExtendedLifetime(evicted) {}
        return result
    }

    func purge() {
        var evicted: [Key: Entry] = [:]
        lock.withLock {
            swap(&evicted, &values)
            bytes = 0
        }
        withExtendedLifetime(evicted) {}
    }
}

/// Each public request gets its own workspace. No temporary sample or recursion state crosses threads.
final class Evaluation {
    private struct ValueKey: Hashable {
        let address: PropertyAddress
        let time: MediaTime
    }

    private struct MatrixKey: Hashable {
        let composition: UUID
        let layer: UUID
        let time: MediaTime
    }

    static let maxNesting = 16
    typealias RunExpression = (String, ExpressionContext, any ExpressionHost) throws(ExpressionError) -> PropertyValue

    private static let programs = SharedLookup<String, Result<ExpressionProgram, ExpressionError>>(capacity: 4096)
    private static let controlResults = SharedLookup<ContentKey, PropertyValue>(capacity: 8192)
    private static let controlCachePressure: any DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { controlResults.purge() }
        source.resume()
        return source
    }()
    let evaluator: Evaluator
    private(set) var interpretedExpressions = 0
    var literalReads: [LiteralReadAddress: PropertyAddress?] = [:]
    var controlValues: [ControlSampleAddress: PropertyValue] = [:]
    private let expressionOverride: RunExpression?
    private var compiled: [String: ExpressionProgram] = [:]
    var index: ProjectIndex { evaluator.index }
    private var values: [ValueKey: PropertyValue] = [:]
    private var inProgress: Set<ValueKey> = []
    private var evaluationStack: [ValueKey] = []
    private var matrices: [MatrixKey: Matrix4] = [:]
    private var diagnosticEvents: [PlanDiagnostic] = []
    var diagnosticCursor: Int { diagnosticEvents.count }
    var diagnostics: [PlanDiagnostic] { diagnostics(since: 0) }
    private(set) var errorCount = 0
    private(set) var lastError: ExpressionError?
    var outlines: [UUID: [UUID: [PropertyNode]]] = [:]

    init(_ evaluator: Evaluator, runExpression: RunExpression? = nil) {
        self.evaluator = evaluator
        self.expressionOverride = runExpression
    }

    private func run(_ source: String, _ context: ExpressionContext) throws(ExpressionError) -> PropertyValue {
        if let expressionOverride { return try expressionOverride(source, context, self) }
        let program: ExpressionProgram
        if let cached = compiled[source] {
            program = cached
        } else {
            program = try Self.programs.get(source) {
                do throws(ExpressionError) { return .success(try ExpressionProgram(source: source)) }
                catch { return .failure(error) }
            }.get()
            compiled[source] = program
        }
        // A nested expression must account for its work in the parent's step budget.
        // At the root, a small, literal arithmetic expression can reuse its result
        // across snapshots once the current document resolves and samples every input.
        if inProgress.count == 1, let inputs = program.controlInputs, let key = controlKey(inputs, source: source, context: context) {
            _ = Self.controlCachePressure
            return try Self.controlResults.get(key) { () throws(ExpressionError) in
                try interpret(program, context)
            }
        }
        return try interpret(program, context)
    }

    private func interpret(_ program: ExpressionProgram, _ context: ExpressionContext) throws(ExpressionError) -> PropertyValue {
        interpretedExpressions += 1
        return try program.evaluate(context, host: self)
    }

    func diagnostic(_ kind: PlanDiagnostic.Kind, layer: Layer, _ message: String) {
        diagnosticEvents.append(PlanDiagnostic(kind, layerID: layer.id, message))
    }

    func diagnostics(since cursor: Int) -> [PlanDiagnostic] {
        var seen: Set<PlanDiagnostic> = []
        return diagnosticEvents.dropFirst(cursor).filter { seen.insert($0).inserted }
    }

    func property(_ address: PropertyAddress) -> (Layer, AnimatedProperty)? {
        guard let composition = index.compositions[address.compositionID],
              let layer = index.layer(address.layerID, in: composition),
              let property = layer.property(at: address.path) else { return nil }
        return (layer, property)
    }

    func evaluate(_ property: AnimatedProperty, address: PropertyAddress, layer: Layer,
                  at time: MediaTime, keyed: PropertyValue? = nil) throws(ExpressionError) -> PropertyValue {
        let keyed = keyed ?? property.value(at: layer.layerTime(at: time))
        guard let expression = property.expression, expression.isEnabled else { return keyed }
        let key = ValueKey(address: address, time: time)
        if let cached = values[key] { return cached }
        guard inProgress.count < 128 else { throw ExpressionError("The expression chain is too deep.") }
        guard inProgress.insert(key).inserted else {
            throw ExpressionError("“\(layer.name)” reads \(address.path) while it is already being evaluated at the same time.")
        }
        evaluationStack.append(key)
        defer {
            evaluationStack.removeLast()
            inProgress.remove(key)
        }
        let context = ExpressionContext(address: address, time: time.seconds, value: keyed)
        let result = try run(expression.text, context)
        guard result.kind == keyed.kind, result.components?.allSatisfy(\.isFinite) != false else {
            throw ExpressionError("The expression produced an invalid value for this property.")
        }
        // A failed nested read can depend on the caller's remaining budget. Memoize values only.
        values[key] = result
        return result
    }

    func sample(_ property: AnimatedProperty, path: PropertyPath, layer: Layer, in composition: UUID,
                at time: MediaTime) -> PropertyValue {
        let keyed = property.value(at: layer.layerTime(at: time))
        guard property.expression?.isEnabled == true else { return keyed }
        let address = PropertyAddress(compositionID: composition, layerID: layer.id, path: path)
        do { return try evaluate(property, address: address, layer: layer, at: time, keyed: keyed) }
        catch {
            errorCount += 1
            lastError = error
            diagnostic(.expressionError, layer: layer, "“\(layer.name)” (\(path)): \(error.description)")
            return keyed
        }
    }

    func sourceTime(_ layer: Layer, in composition: Composition, at time: MediaTime, duration: MediaTime) -> MediaTime {
        if layer.isTimeRemapEnabled {
            let seconds = sample(layer.timeRemap, path: .timeRemap, layer: layer, in: composition.id, at: time).number ?? 0
            return MediaTime(seconds: seconds)
        }
        return sourceTimeFromStretch(layer, at: time, duration: duration)
    }

    func matrix(_ layerID: UUID, in compositionID: UUID, at time: MediaTime) -> Matrix4 {
        guard let composition = index.compositions[compositionID], let layer = index.layer(layerID, in: composition) else { return .identity }
        return matrix(layer, in: composition, at: time)
    }

    func matrix(_ layer: Layer, in composition: Composition, at time: MediaTime) -> Matrix4 {
        guard layer.parentID != nil else { return localMatrix(layer, in: composition.id, at: time) }
        // Walk iteratively so a large one-way rig cannot overflow the stack. Populate the ancestor
        // cache only after the entire chain is sampled successfully.
        let initialErrors = errorCount
        var chain: [(MatrixKey, Layer)] = []
        var visiting = Set<UUID>()
        var next: Layer? = layer
        var world = Matrix4.identity
        while let current = next {
            let key = MatrixKey(composition: composition.id, layer: current.id, time: time)
            if let cached = matrices[key] {
                world = cached
                break
            }
            guard visiting.insert(current.id).inserted else {
                diagnostic(.cycle, layer: layer, "“\(layer.name)” has a cycle in its parent chain.")
                return localMatrix(layer, in: composition.id, at: time)
            }
            chain.append((key, current))
            next = current.parentID.flatMap { index.layer($0, in: composition) }
        }
        for entry in chain.reversed() {
            world = world * localMatrix(entry.1, in: composition.id, at: time)
            if errorCount == initialErrors { matrices[entry.0] = world }
        }
        return world
    }

    func isActiveEvaluation(_ address: PropertyAddress, at time: MediaTime) -> Bool {
        guard let active = evaluationStack.last else { return false }
        return active.address == address && (active.time == time || MediaTime(seconds: active.time.seconds) == time)
    }

    func isActiveProperty(_ address: PropertyAddress) -> Bool {
        evaluationStack.last?.address == address
    }

    func samplePosition(_ layer: Layer, in compositionID: UUID, at time: MediaTime) -> PropertyValue {
        guard let separated = layer.transform.separatedPosition else {
            return sample(layer.transform.position, path: .position, layer: layer, in: compositionID, at: time)
        }
        let x = sample(separated.x, path: .xPosition, layer: layer, in: compositionID, at: time).number ?? 0
        let y = sample(separated.y, path: .yPosition, layer: layer, in: compositionID, at: time).number ?? 0
        if layer.switches.is3D || layer.source.camera != nil {
            let z = sample(separated.z, path: .zPosition, layer: layer, in: compositionID, at: time).number ?? 0
            return .vec3(Vec3(x, y, z))
        }
        return .vec2(Vec2(x, y))
    }

    private func localMatrix(_ layer: Layer, in compositionID: UUID, at time: MediaTime) -> Matrix4 {
        let transform = layer.transform
        func read(_ property: AnimatedProperty, _ path: PropertyPath) -> PropertyValue {
            sample(property, path: path, layer: layer, in: compositionID, at: time)
        }
        let anchor = read(transform.anchorPoint, .anchorPoint).vec3 ?? .zero
        let position = samplePosition(layer, in: compositionID, at: time).vec3 ?? .zero
        let sampledScale = read(transform.scale, .scale)
        let scale: Vec3
        if case .vec2(let planar) = sampledScale { scale = Vec3(planar.x, planar.y, 100) }
        else { scale = sampledScale.vec3 ?? Vec3(100, 100, 100) }
        let rotation = read(transform.rotation, .rotation).number ?? 0
        let is3D = layer.switches.is3D || layer.source.camera != nil
        return LayerTransform.matrix(anchorPoint: anchor, position: position, scale: scale, rotation: rotation,
                                     orientation: is3D ? read(transform.orientation, .orientation).vec3 ?? .zero : .zero,
                                     xRotation: is3D ? read(transform.xRotation, .xRotation).number ?? 0 : 0,
                                     yRotation: is3D ? read(transform.yRotation, .yRotation).number ?? 0 : 0,
                                     is3D: is3D)
    }
}

/// Saturates malformed or extreme clock offsets before the Core tick conversion can overflow.
func scaledTime(_ time: MediaTime, by rate: Double) -> MediaTime {
    guard time != .zero else { return .zero }
    let ticks = Double(time.ticks) * rate
    guard !ticks.isNaN else { return .zero }
    let limit = Double(Int64.max / 4)
    return MediaTime(ticks: Int64(min(max(-limit, ticks.rounded()), limit)))
}

func sourceTimeFromStretch(_ layer: Layer, at time: MediaTime, duration: MediaTime) -> MediaTime {
    let local = layer.layerTime(at: time)
    guard layer.stretch.isFinite, layer.stretch != 0 else { return local }
    let magnitude = 100 / abs(layer.stretch)
    // Core owns the clock convention. The fallback only handles values too large for its conversion.
    if abs(Double(local.ticks) * magnitude) < Double(Int64.max / 4) {
        return layer.sourceTime(at: time, sourceDuration: duration)
    }
    let offset = scaledTime(local, by: magnitude)
    return layer.stretch < 0 ? duration - offset : offset
}
