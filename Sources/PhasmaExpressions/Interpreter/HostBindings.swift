import Foundation
import PhasmaCore
import simd

extension Runtime {
    static let propertyMethods: Set<String> = [
        "valueAtTime", "velocityAtTime", "speedAtTime", "key", "nearestKey", "loopIn", "loopOut",
        "loopInDuration", "loopOutDuration", "propertyGroup", "wiggle", "temporalWiggle", "smooth"
    ]

    static let transformNames: Set<String> = [
        "anchorPoint", "position", "xPosition", "yPosition", "zPosition",
        "scale", "rotation", "opacity", "orientation", "xRotation", "yRotation", "zRotation"
    ]

    static let layerMethods: Set<String> = [
        "effect", "mask", "content", "sourceRectAtTime", "toComp", "fromComp", "toWorld", "fromWorld",
        "toCompVec", "fromCompVec", "toWorldVec", "fromWorldVec", "sampleImage"
    ]

    var metadata: (any ExpressionHostMetadata)? { host as? any ExpressionHostMetadata }

    func hostOperation<T>(_ operation: () throws -> T) throws -> T {
        try charge()
        do {
            let result = try operation()
            try charge(0)
            return result
        } catch let failure as ExecutionLimit {
            throw failure
        } catch let diagnostic as ExpressionError {
            try charge(0)
            if diagnostic.line != nil, diagnostic.column != nil { throw diagnostic }
            throw error(diagnostic.message)
        } catch {
            try charge(0)
            if let error = error as? PhasmaError { throw self.error(error.description) }
            throw self.error("The expression host could not supply the requested value.")
        }
    }

    func currentComp() throws -> ExpressionComposition? {
        if !compLookedUp {
            currentCompCache = try hostOperation { host.composition(context.address.compositionID) }
            compLookedUp = true
        }
        return currentCompCache
    }

    func currentLayer() throws -> ExpressionLayer? {
        if !layerLookedUp {
            if let comp = try currentComp(), comp.layerCount > 0 {
                for index in 1...comp.layerCount {
                    if let layer = try hostOperation({ host.layer(in: comp.compositionID, index: index) }),
                       layer.layerID == context.address.layerID {
                        currentLayerCache = layer
                        break
                    }
                }
            }
            layerLookedUp = true
        }
        return currentLayerCache
    }

    var ownProperty: PropertyProxy {
        PropertyProxy(layer: nil, steps: context.address.path.components, address: context.address)
    }

    func stepName(_ value: JSValue) throws -> String {
        switch try read(value) {
        case .string(let name): return name
        case .number(let number):
            guard let index = Int(exactly: number), index > 0 else { throw error("The index must be a positive integer.") }
            return String(index)
        default: throw error("A name or one-based index is required.")
        }
    }

    func proxyMember(_ proxy: PropertyProxy, _ key: String) throws -> JSValue {
        guard proxy.steps.count < 48 else { try limit("The expression exceeded its property group depth limit.") }
        let layer = try proxy.layer ?? currentLayer()
        return .property(PropertyProxy(layer: layer, steps: proxy.steps + [key]))
    }

    func resolve(_ proxy: PropertyProxy) throws -> PropertyAddress {
        if let address = proxy.address { return address }
        guard let layer = try proxy.layer ?? currentLayer(),
              let address = try hostOperation({ host.property(of: layer, steps: proxy.steps) }) else {
            throw error("The property “\(proxy.steps.joined(separator: "/"))” could not be found.")
        }
        return address
    }

    func propertyValue(_ proxy: PropertyProxy, time: Double, forcePreExpression: Bool = false) throws -> JSValue {
        guard time.isFinite else { throw error("The sample time must be finite.") }
        let address = try resolve(proxy)
        let own = proxy.address == context.address
        if own, time == context.time { return try fromProperty(context.value, at: address) }
        let value = try hostOperation {
            try host.value(of: address, at: time, preExpression: own || forcePreExpression)
        }
        guard let value else { throw error("The host has no value for “\(address.path.description)”.") }
        return try fromProperty(value, at: address)
    }

    func optionalValue(_ args: [JSValue], _ index: Int, fallback: Double) throws -> Double {
        args.isUndefined(index) ? fallback : try number(args[index])
    }

    func finiteArgument(_ args: [JSValue], _ index: Int, fallback: Double? = nil) throws -> Double {
        let value: Double
        if let fallback { value = try optionalValue(args, index, fallback: fallback) }
        else { value = try number(args.at(index)) }
        guard value.isFinite else { throw error("Argument \(index + 1) must be finite.") }
        return value
    }

    func hostMember(_ receiver: JSValue, _ key: String) throws -> JSValue {
        switch receiver {
        case .composition(let comp):
            switch key {
            case "width": return .number(comp.width)
            case "height": return .number(comp.height)
            case "duration": return .number(comp.duration)
            case "frameDuration": return .number(comp.frameDuration)
            case "numLayers": return .number(Double(comp.layerCount))
            case "name": return .string(comp.name)
            case "displayStartTime": return .number(try displaySettings(comp.compositionID).startTime)
            case "ntscDropFrame": return .bool(try displaySettings(comp.compositionID).dropFrame)
            case "layer": return .builtin(.composition(comp, key))
            case "marker": return .markers(nil, comp.compositionID)
            case "activeCamera":
                let camera = try hostOperation { metadata?.expressionActiveCamera(in: comp.compositionID, at: context.time) }
                return camera.map(JSValue.layer) ?? .null
            case "bgColor":
                guard let color = try hostOperation({ metadata?.expressionBackground(in: comp.compositionID) }) else {
                    throw error("bgColor requires composition background metadata from the host.")
                }
                return try fromProperty(.color(color))
            default: throw error("The composition has no supported member “\(key)”.")
            }
        case .layer(let layer):
            switch key {
            case "name": return .string(layer.name)
            case "index": return .number(Double(layer.index))
            case "width": return .number(layer.width)
            case "height": return .number(layer.height)
            case "inPoint": return .number(layer.inPoint)
            case "outPoint": return .number(layer.outPoint)
            case "startTime": return .number(layer.startTime)
            case "hasParent": return .bool(layer.hasParent)
            case "parent":
                guard let parent = try hostOperation({ host.parent(of: layer) }) else {
                    throw error("The layer “\(layer.name)” has no parent.")
                }
                return .layer(parent)
            case "sourceText": return .property(.init(layer: layer, steps: ["text", "sourceText"]))
            case "text", "transform": return .property(.init(layer: layer, steps: [key]))
            case "marker": return .markers(layer, layer.compositionID)
            default:
                if Self.layerMethods.contains(key) { return .builtin(.layer(layer, key)) }
                if Self.transformNames.contains(key) {
                    return .property(.init(layer: layer, steps: ["transform", key == "zRotation" ? "rotation" : key]))
                }
                throw error("The layer has no supported member “\(key)”.")
            }
        case .property(let proxy):
            switch key {
            case "value": return try propertyValue(proxy, time: context.time)
            case "velocity": return try propertyVelocity(proxy, time: context.time, speed: false)
            case "speed": return try propertyVelocity(proxy, time: context.time, speed: true)
            case "numKeys":
                let address = try resolve(proxy)
                return .number(Double(try hostOperation { host.keys(of: address) }.count))
            case "name", "propertyIndex":
                if let layer = try proxy.layer ?? currentLayer(),
                   let info = try hostOperation({ metadata?.expressionPropertyMetadata(in: layer, steps: proxy.steps) }) {
                    return key == "name" ? .string(info.name) : .number(Double(info.index))
                }
                if key == "name", let name = proxy.steps.last { return .string(name) }
                if let ordinal = proxy.steps.last.flatMap(Int.init), ordinal > 0 { return .number(Double(ordinal)) }
                throw error("propertyIndex requires property metadata from the host.")
            case "style" where proxy.steps.last == "sourceText":
                return try sourceTextStyle(proxy, at: context.time)
            default:
                if Self.propertyMethods.contains(key) { return .builtin(.property(proxy, key)) }
                if key == "content", proxy.steps.first == "contents" { return .builtin(.property(proxy, "content")) }
                if key == "length" || canonicalIndex(key) != nil || Self.stringMethods.contains(key) || Self.arrayMethods.contains(key) {
                    let value = try propertyValue(proxy, time: context.time)
                    return try member(value, key)
                }
                return try proxyMember(proxy, mappedStep(key, in: proxy))
            }
        case .key(let frame):
            switch key {
            case "index": return .number(Double(frame.index))
            case "time": return .number(frame.time)
            case "value", "comment": return try fromProperty(frame.value)
            default: throw error("The key has no supported member “\(key)”.")
            }
        case .markers(let layer, let composition):
            if key == "numKeys" {
                return .number(Double(try hostOperation { host.markers(of: layer, in: composition) }.count))
            }
            if key == "key" || key == "nearestKey" { return .builtin(.marker(layer, composition, key)) }
            throw error("The marker group has no supported member “\(key)”.")
        default: throw error("This value has no supported member “\(key)”.")
        }
    }

    private func mappedStep(_ key: String, in proxy: PropertyProxy) -> String {
        if proxy.steps.last == "transform", key == "zRotation" { return "rotation" }
        if proxy.steps.first == "masks" {
            switch key {
            case "maskPath": return "path"
            case "maskOpacity": return "opacity"
            case "maskFeather": return "feather"
            case "maskExpansion": return "expansion"
            default: break
            }
        }
        return key
    }

    func displaySettings(_ composition: UUID) throws -> ExpressionTimeDisplay {
        try hostOperation { metadata?.expressionTimeDisplay(in: composition) } ?? ExpressionTimeDisplay()
    }

    func compCall(_ comp: ExpressionComposition, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let selected: ExpressionLayer?
        switch try read(args.at(0)) {
        case .string(let name):
            selected = try hostOperation { host.layer(in: comp.compositionID, named: name) }
        case .number(let number):
            guard let index = Int(exactly: number), index > 0 else { throw error("Layer indices start at one.") }
            selected = try hostOperation { host.layer(in: comp.compositionID, index: index) }
        case .layer(let base):
            guard base.compositionID == comp.compositionID,
                  let offset = Int(exactly: try number(args.at(1))) else {
                throw error("A relative layer lookup needs a layer in this composition and an integer offset.")
            }
            let (index, overflow) = base.index.addingReportingOverflow(offset)
            guard !overflow, index > 0 else { throw error("The relative layer index is outside the composition.") }
            selected = try hostOperation { host.layer(in: comp.compositionID, index: index) }
        default: throw error("Layer lookup needs a name, an index, or a layer and a relative index.")
        }
        guard let selected else { throw error("The requested layer could not be found in “\(comp.name)”.") }
        return .layer(selected)
    }

    func layerCall(_ layer: ExpressionLayer, _ method: String, _ args: [JSValue]) throws -> JSValue {
        switch method {
        case "effect", "mask", "content":
            let step = try stepName(args.at(0))
            let group = method == "content" ? "contents" : method + "s"
            return .property(.init(layer: layer, steps: [group, step]))
        case "sourceRectAtTime":
            let time = try finiteArgument(args, 0, fallback: context.time)
            let includeExtents = try truth(args.at(1))
            let rect = try hostOperation {
                if let metadata { return try metadata.expressionSourceRect(of: layer, at: time, includeExtents: includeExtents) }
                return try host.sourceRect(of: layer, at: time)
            }
            return try object([("left", .number(rect.x)), ("top", .number(rect.y)),
                               ("width", .number(rect.width)), ("height", .number(rect.height))])
        case "sampleImage":
            throw error("sampleImage is not supported yet.")
        default:
            return try convertLayerSpace(layer, method, args)
        }
    }

    private func convertLayerSpace(_ layer: ExpressionLayer, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let point = try components(args.at(0), strict: true)
        guard (2...3).contains(point.count), point.allSatisfy(\.isFinite) else {
            throw error("A layer-space conversion needs a finite 2D or 3D point or vector.")
        }
        let time = try finiteArgument(args, 1, fallback: context.time)
        var matrix: Matrix4
        let worldSpace3D: Bool
        if method.contains("World"),
           let world = try hostOperation({ try metadata?.expressionLayerToWorld(layer, at: time) }) {
            matrix = world
            worldSpace3D = true
        } else {
            matrix = try hostOperation { try host.layerToComposition(layer, at: time) }
            worldSpace3D = false
        }
        if method.hasPrefix("from") {
            guard matrix.isInvertible else { throw error("The layer transform has no inverse.") }
            matrix = matrix.inverse
        }
        let v = Vec3(point[0], point[1], point.count == 3 ? point[2] : 0)
        let result: Vec3
        if method.hasSuffix("Vec") {
            let r = matrix.simd * SIMD4(v.x, v.y, v.z, 0)
            result = Vec3(r.x, r.y, r.z)
        } else {
            result = matrix.apply(v)
        }
        if point.count == 2, matrix.isAffine2D, !worldSpace3D { return try numericArray([result.x, result.y]) }
        return try numericArray([result.x, result.y, result.z])
    }

    func propertyVelocity(_ proxy: PropertyProxy, time: Double, speed: Bool) throws -> JSValue {
        let address = try resolve(proxy)
        let velocity = try hostOperation { try host.velocity(of: address, at: time) }
        try checkCollection(velocity.count)
        try charge(velocity.count)
        if speed { return .number(velocity.reduce(0) { hypot($0, $1) }) }
        if velocity.count <= 1 { return .number(velocity.first ?? 0) }
        return try numericArray(velocity)
    }

    func keyCall(_ keys: [ExpressionKey], _ method: String, _ argument: JSValue, markers: Bool = false) throws -> JSValue {
        if method == "nearestKey" {
            let time = try finiteArgument([argument], 0)
            guard !keys.isEmpty else { throw error("There are no keys on this property or marker group.") }
            var lower = 0
            var upper = keys.count
            while lower < upper {
                try charge()
                let mid = lower + (upper - lower) / 2
                if keys[mid].time < time { lower = mid + 1 }
                else { upper = mid }
            }
            if lower == keys.count || (lower > 0 && time - keys[lower - 1].time <= keys[lower].time - time) {
                lower -= 1
            }
            return .key(keys[lower])
        }
        if markers, case .string(let name) = try read(argument) {
            for key in keys {
                try charge()
                if key.value.string == name { return .key(key) }
            }
            throw error("There is no marker named “\(name)”.")
        }
        let index = try number(argument)
        guard let i = Int(exactly: index), i > 0, i <= keys.count else {
            throw error("The key index is outside the one-based key range.")
        }
        return .key(keys[i - 1])
    }
}
