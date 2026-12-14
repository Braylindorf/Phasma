import Foundation

extension Marker {
    enum CodingKeys: String, CodingKey { case id, time, duration, comment, label }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, or: UUID()), time: try c.value(.time, or: .zero),
                  duration: try c.value(.duration, or: .zero), comment: try c.value(.comment, or: ""),
                  label: c.lenient(.label, or: .teal))
    }
}

extension TrackMatte {
    enum CodingKeys: String, CodingKey { case layerID, channel, isInverted }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(layerID: try c.decode(UUID.self, forKey: .layerID),
                  channel: c.lenient(.channel, or: .alpha), isInverted: try c.value(.isInverted, or: false))
    }
}

extension SolidSource {
    enum CodingKeys: String, CodingKey { case color, size }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(color: try c.value(.color, or: .white), size: try c.value(.size, or: .hd1080))
    }
}

extension CameraData {
    enum CodingKeys: String, CodingKey { case isTwoNode, properties }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isTwoNode: try c.value(.isTwoNode, or: true))
        if c.contains(.properties) { properties = c.lenientDictionary(.properties) }
    }
}

extension ShapeLayerData {
    enum CodingKeys: String, CodingKey { case contents }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(contents: try c.lenientArray(.contents))
    }
}

extension TextLayerData {
    enum CodingKeys: String, CodingKey { case sourceText, animators, pathOptions, outline }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        sourceText = c.lenient(.sourceText, or: sourceText)
        (animators, opaqueAnimators) = try c.arrayKeepingUnreadable(.animators)
        pathOptions = (try? c.decodeIfPresent(TextPathOptions.self, forKey: .pathOptions)) ?? nil
        outline = (try? c.decodeIfPresent(TextOutlineAppearance.self, forKey: .outline)) ?? nil
        opaqueFields = try decoder.extraFields(excluding: CodingKeys.self)
        // An outline this version can't read is kept as it was written.
        if outline == nil, let raw: OpaqueProjectValue = c.lenientOptional(.outline), raw != .null { opaqueFields["outline"] = raw }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.encodeExtraFields(outline == nil ? opaqueFields : opaqueFields.filter { $0.key != "outline" })
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sourceText, forKey: .sourceText)
        var list = c.nestedUnkeyedContainer(forKey: .animators)
        for animator in animators { try list.encode(animator) }
        for raw in opaqueAnimators { try list.encode(raw) }
        try c.encodeIfPresent(pathOptions, forKey: .pathOptions)
        try c.encodeIfPresent(outline, forKey: .outline)
    }
}

extension TextOutlineAppearance {
    enum CodingKeys: String, CodingKey { case properties }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(properties: c.lenientDictionary(.properties))
        opaqueFields = try decoder.extraFields(excluding: CodingKeys.self)
        let raw: [String: OpaqueProjectValue] = c.lenient(.properties, or: [:])
        opaqueProperties = raw.filter { properties[$0.key] == nil }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.encodeExtraFields(opaqueFields)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeProperties(properties, opaque: opaqueProperties, forKey: .properties)
    }
}

extension TextDocument {
    enum CodingKeys: String, CodingKey { case text, style, runs, justification, boxSize }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(text: try c.value(.text, or: ""), style: try c.value(.style, or: TextStyle()),
                  runs: try c.lenientArray(.runs), justification: c.lenient(.justification, or: .left),
                  boxSize: c.lenientOptional(.boxSize))
    }
}

extension TextStyleRun {
    enum CodingKeys: String, CodingKey { case location, length, style }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(location: try c.value(.location, or: 0), length: try c.value(.length, or: 0),
                  style: try c.value(.style, or: TextStyle()))
    }
}

extension TextStyle {
    enum CodingKeys: String, CodingKey { case fontName, fontSize, fillColor, strokeColor, strokeWidth, strokeOverFill, tracking, leading, baselineShift, horizontalScale, verticalScale, allCaps, fauxBold, fauxItalic }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(fontName: try c.value(.fontName, or: "HelveticaNeue"),
                  fontSize: try c.value(.fontSize, or: 72),
                  fillColor: c.lenientOptional(.fillColor), strokeColor: c.lenientOptional(.strokeColor),
                  strokeWidth: try c.value(.strokeWidth, or: 0), strokeOverFill: try c.value(.strokeOverFill, or: false),
                  tracking: try c.value(.tracking, or: 0), leading: c.lenientOptional(.leading),
                  baselineShift: try c.value(.baselineShift, or: 0),
                  horizontalScale: try c.value(.horizontalScale, or: 100),
                  verticalScale: try c.value(.verticalScale, or: 100),
                  allCaps: try c.value(.allCaps, or: false),
                  fauxBold: try c.value(.fauxBold, or: false), fauxItalic: try c.value(.fauxItalic, or: false))
    }
}

extension TextAnimator {
    enum CodingKeys: String, CodingKey { case id, name, isEnabled, selectors, groupingID, clipID, properties }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var selectors = [TextRangeSelector()]
        var unreadable: [OpaqueProjectValue] = []
        if c.contains(.selectors) { (selectors, unreadable) = try c.arrayKeepingUnreadable(.selectors) }
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: "Animator 1"),
                  isEnabled: try c.value(.isEnabled, or: true), selectors: selectors,
                  groupingID: try c.value(.groupingID, or: TextAnimatorGrouping.character),
                  clipID: try c.value(.clipID, or: TextAnimatorClip.none),
                  properties: c.lenientDictionary(.properties))
        opaqueSelectors = unreadable
        opaqueFields = try decoder.extraFields(excluding: CodingKeys.self)
        let raw: [String: OpaqueProjectValue] = c.lenient(.properties, or: [:])
        opaqueProperties = raw.filter { properties[$0.key] == nil }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.encodeExtraFields(opaqueFields)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(isEnabled, forKey: .isEnabled)
        var list = c.nestedUnkeyedContainer(forKey: .selectors)
        for selector in selectors { try list.encode(selector) }
        for raw in opaqueSelectors { try list.encode(raw) }
        if groupingID != TextAnimatorGrouping.character { try c.encode(groupingID, forKey: .groupingID) }
        if clipID != TextAnimatorClip.none { try c.encode(clipID, forKey: .clipID) }
        try c.encodeProperties(properties, opaque: opaqueProperties, forKey: .properties)
    }
}

extension TextRangeSelector {
    enum CodingKeys: String, CodingKey {
        case id, name, kindID, modeID, unit, shape, randomizeOrder, orderID, responseID, polarityID, timing, properties
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: "Range Selector 1"),
                  randomizeOrder: try c.value(.randomizeOrder, or: false), properties: c.lenientDictionary(.properties))
        kindID = try c.value(.kindID, or: TextSelectorKind.range)
        modeID = try c.value(.modeID, or: TextSelectorMode.add)
        orderID = try c.value(.orderID, or: TextSequenceOrder.forward)
        responseID = try c.value(.responseID, or: TextSequenceResponse.ease)
        polarityID = try c.value(.polarityID, or: TextSequencePolarity.reveal)
        timing = c.lenientOptional(.timing)
        opaqueFields = try decoder.extraFields(excluding: CodingKeys.self)
        // A unit or a shape added later: the selector is kept as written and not drawn.
        let unitName = try c.value(.unit, or: TextSelectorUnit.characters.rawValue)
        let shapeName = try c.value(.shape, or: TextSelectorShape.square.rawValue)
        if let known = TextSelectorUnit(rawValue: unitName) { unit = known } else { unknownUnit = unitName }
        if let known = TextSelectorShape(rawValue: shapeName) { shape = known } else { unknownShape = shapeName }
        if timing == nil, let raw: OpaqueProjectValue = c.lenientOptional(.timing), raw != .null { opaqueFields["timing"] = raw }
        let raw: [String: OpaqueProjectValue] = c.lenient(.properties, or: [:])
        opaqueProperties = raw.filter { properties[$0.key] == nil }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.encodeExtraFields(timing == nil ? opaqueFields : opaqueFields.filter { $0.key != "timing" })
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        // Round 1's files had no kind or mode: a plain range selector is written the way they wrote it.
        if kindID != TextSelectorKind.range { try c.encode(kindID, forKey: .kindID) }
        if modeID != TextSelectorMode.add { try c.encode(modeID, forKey: .modeID) }
        try c.encode(unknownUnit ?? unit.rawValue, forKey: .unit)
        try c.encode(unknownShape ?? shape.rawValue, forKey: .shape)
        try c.encode(randomizeOrder, forKey: .randomizeOrder)
        if kindID == TextSelectorKind.sequence || orderID != TextSequenceOrder.forward { try c.encode(orderID, forKey: .orderID) }
        if kindID == TextSelectorKind.sequence || responseID != TextSequenceResponse.ease { try c.encode(responseID, forKey: .responseID) }
        if kindID == TextSelectorKind.sequence || polarityID != TextSequencePolarity.reveal { try c.encode(polarityID, forKey: .polarityID) }
        try c.encodeIfPresent(timing, forKey: .timing)
        try c.encodeProperties(properties, opaque: opaqueProperties, forKey: .properties)
    }
}

extension KeyedDecodingContainer {
    /// An array at `key`: the elements this version can read, and the ones it can't as they were
    /// written (so saving the file again loses nothing).
    func arrayKeepingUnreadable<T: Decodable>(_ key: Key) throws -> ([T], [OpaqueProjectValue]) {
        guard contains(key), try !decodeNil(forKey: key) else { return ([], []) }
        let raw: [OpaqueProjectValue] = lenient(key, or: [])
        var container = try nestedUnkeyedContainer(forKey: key)
        var result: [T] = [], unreadable: [OpaqueProjectValue] = []
        var index = 0
        while !container.isAtEnd {
            if let element = try? container.decode(T.self) { result.append(element) }
            else if (try? container.decode(OpaqueProjectValue.self)) != nil {
                if raw.indices.contains(index) { unreadable.append(raw[index]) }
            } else { break }
            index += 1
        }
        return (result, unreadable)
    }
}

extension KeyedEncodingContainer {
    /// A property dictionary with the entries this version couldn't read written back beside it.
    mutating func encodeProperties(_ properties: [String: AnimatedProperty], opaque: [String: OpaqueProjectValue], forKey key: Key) throws {
        var values = nestedContainer(keyedBy: AnyCodingKey.self, forKey: key)
        for (name, value) in opaque where properties[name] == nil { try values.encode(value, forKey: AnyCodingKey(stringValue: name)) }
        for (name, value) in properties { try values.encode(value, forKey: AnyCodingKey(stringValue: name)) }
    }
}

extension TemporalEase {
    enum CodingKeys: String, CodingKey { case influence, speed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(influence: try c.value(.influence, or: 1.0 / 6), speed: try c.value(.speed, or: 0))
    }
}

extension ExpressionSource {
    enum CodingKeys: String, CodingKey { case text, isEnabled }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.value(.text, or: ""), isEnabled: try c.value(.isEnabled, or: true))
    }
}

extension TimeRange {
    enum CodingKeys: String, CodingKey { case start, duration }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(start: try c.value(.start, or: .zero), duration: try c.value(.duration, or: .zero))
    }
}

extension FrameRate {
    enum CodingKeys: String, CodingKey { case numerator, denominator }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        numerator = try c.value(.numerator, or: 30)
        denominator = try c.value(.denominator, or: 1)
    }
}

extension PathVertex {
    enum CodingKeys: String, CodingKey { case point, inTangent, outTangent }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.value(.point, or: .zero), inTangent: try c.value(.inTangent, or: .zero),
                  outTangent: try c.value(.outTangent, or: .zero))
    }
}

extension PathContour {
    enum CodingKeys: String, CodingKey { case vertices, isClosed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(vertices: try c.lenientArray(.vertices), isClosed: try c.value(.isClosed, or: true))
    }
}

extension BezierPath {
    enum CodingKeys: String, CodingKey { case contours }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(contours: try c.lenientArray(.contours))
    }
}

extension GradientStop {
    enum CodingKeys: String, CodingKey { case offset, color, midpoint }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(offset: try c.value(.offset, or: 0), color: try c.value(.color, or: .black),
                  midpoint: try c.value(.midpoint, or: 0.5))
    }
}

extension Gradient {
    enum CodingKeys: String, CodingKey { case stops }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(stops: try c.lenientArray(.stops))
    }
}

extension CurvePoint {
    enum CodingKeys: String, CodingKey { case x, y }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try c.value(.x, or: 0), y: try c.value(.y, or: 0))
    }
}
