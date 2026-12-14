import PhasmaCore

extension Runtime {
    func sourceTextStyle(_ proxy: PropertyProxy, at time: Double) throws -> JSValue {
        let address = try resolve(proxy)
        let document = address == context.address && time == context.time
            ? context.value.text
            : try hostOperation { try host.value(of: address, at: time, preExpression: address == context.address)?.text }
        guard let document else { throw error("This property has no Source Text style.") }
        var result = document
        // The style object represents the first character's style. Style setters act on the
        // whole result, so existing styled runs only survive when the object is read unchanged.
        if let first = document.runs.first(where: { $0.location == 0 && $0.length > 0 }) {
            result.style = first.style
        }
        return .opaque(.text(result))
    }

    func styleMember(_ document: TextDocument, _ key: String) throws -> JSValue {
        switch key {
        case "font": return .string(document.style.fontName)
        case "fontSize": return .number(document.style.fontSize)
        case "fillColor":
            let color = document.style.fillColor ?? .clear
            return try numericArray([color.red, color.green, color.blue])
        case "tracking": return .number(document.style.tracking)
        case "applyFill": return .bool(document.style.fillColor != nil)
        case "setFont", "setFontSize", "setFillColor", "setTracking", "setText":
            return .builtin(.style(document, key))
        default: return .undefined
        }
    }

    func styleCall(_ source: TextDocument, _ method: String, _ args: [JSValue]) throws -> JSValue {
        var document = source
        switch method {
        case "setFont": document.style.fontName = try boundedString(string(args.at(0)))
        case "setFontSize":
            let size = try finiteArgument(args, 0)
            guard size > 0 else { throw error("Font size must be positive.") }
            document.style.fontSize = size
        case "setFillColor":
            let rgb = try components(args.at(0), strict: true)
            guard (3...4).contains(rgb.count), rgb.allSatisfy(\.isFinite) else {
                throw error("Fill colour needs three or four finite numeric components.")
            }
            document.style.fillColor = RGBAColor(red: rgb[0], green: rgb[1], blue: rgb[2],
                                                 alpha: rgb.count == 4 ? rgb[3] : 1)
        case "setTracking": document.style.tracking = try finiteArgument(args, 0)
        case "setText": document.text = try boundedString(string(args.at(0)))
        default: throw error("The Source Text style method is unsupported.")
        }
        document.runs.removeAll()
        return .opaque(.text(document))
    }
}
