// OWNER: Library workstream (T1). Focus & Blur: depth of field travelling through the type.
//
// Blur radii are pixels (the renderer's unit, not ems): 8–14 px reads as out of focus from 24 px
// to 200 px type. Blur settles on `glide` (out-expo): the last pixel of softness goes quickly, so
// the type is crisp well before the window ends.
import Foundation

enum FocusEffects {
    static let all: [TextEffectEntry] = [blurIn, blurOut, lensPull, focusScan, focusWave, collapse]

    static let family = TextEffectFamily.focus

    static func blur(_ radius: Double) -> PropertyValue { .vec2(Vec2(radius, radius)) }

    static let blurIn = TextEffectEntry.make(
        "text.focus.blurIn", "Blur In", family: family, motion: .entrance,
        summary: "Each unit sharpens out of a soft haze as it fades in.",
        parameters: [.duration(0.8), .stagger(50), .blur(14), .startOpacity(0), .basedOn(0), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [
                .effect("Focus", [gesture.selector("Focus", .glide)], grouping: units.grouping, ["blur": blur(v.number("blur", 14, in: 0...200))]),
                EntranceEffects.fade(gesture, share: 0.6, from: v.number("startOpacity", 0, in: 0...100), grouping: units.grouping),
            ]
        }

    static let blurOut = TextEffectEntry.make(
        "text.focus.blurOut", "Blur Out", family: family, motion: .exit,
        summary: "Each unit dissolves into a soft haze and fades away.",
        parameters: [.duration(0.45), .stagger(50), .blur(14), .endOpacity(0), .basedOn(0), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            return [
                .effect("Defocus", [gesture.selector("Defocus", .named(TextSequenceResponse.inExpo))], grouping: units.grouping,
                        ["blur": blur(v.number("blur", 14, in: 0...200))]),
                ExitEffects.fade(gesture, share: 0.65, to: v.number("endOpacity", 0, in: 0...100), grouping: units.grouping),
            ]
        }

    static let lensPull = TextEffectEntry.make(
        "text.focus.lensPull", "Lens Pull", family: family, motion: .entrance,
        summary: "Enlarged, soft words contract about their centres and pull into sharp focus.",
        parameters: [.duration(0.8), .stagger(40), .scalePercent(150, "Start Scale"), .blur(12), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let scale = v.number("scalePercent", 150, in: 0...1000)
            return [
                .effect("Pull", [gesture.selector("Pull", .arrive)], grouping: units.grouping,
                        ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)]),
                .effect("Focus", [gesture.selector("Focus", .glide)], grouping: units.grouping, ["blur": blur(v.number("blur", 12, in: 0...200))]),
                EntranceEffects.fade(gesture, share: 0.45, grouping: units.grouping),
            ]
        }

    /// Soft everywhere, sharp inside a band that crosses in reading order; the softness itself
    /// clears over the whole gesture so the line ends sharp. The band is a front minus a later front.
    static let focusScan = TextEffectEntry.make(
        "text.focus.focusScan", "Focus Scan", family: family, motion: .entrance,
        summary: "A narrow band of sharpness reads across a soft, dim line, which comes into focus behind it.",
        parameters: [.duration(1), .stagger(75), .blur(9), .startOpacity(35), .basedOn(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let field = TextGesture(anchorID: TextSequenceAnchor.layerIn, duration: v.duration, offset: v.delay, spread: 0, unit: units.unit)
            let lead = gesture.window(0, 0.5).selector("Band Lead", .swell, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.subtract)
            let tail = gesture.window(0.5, 1).selector("Band Tail", .swell, polarity: TextSequencePolarity.apply)
            return [.effect("Soft Field", [field.selector("Field", .named(TextSequenceResponse.inOutQuart)), lead, tail], grouping: units.grouping,
                            ["blur": blur(v.number("blur", 9, in: 0...200)), "opacity": .number(v.number("startOpacity", 35, in: 0...100))])]
        }

    /// An emphasis: each unit blurs and dims in its window's first half and recovers in the second.
    static let focusWave = TextEffectEntry.make(
        "text.focus.focusWave", "Focus Wave", family: family, motion: .emphasis,
        summary: "A wave of defocus rolls through sharp text once; the line is crisp before and after.",
        parameters: [.duration(0.9), .stagger(70), .blur(10), .delay(0), .basedOn(0)]) { v in
            let units = v.units, gesture = v.gesture(.emphasis)
            let rise = gesture.window(0, 0.45).selector("Soften", .swell, polarity: TextSequencePolarity.apply)
            let fall = gesture.window(0.45, 1).selector("Sharpen", .swell, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.subtract)
            return [.effect("Wave", [rise, fall], grouping: units.grouping,
                            ["blur": blur(v.number("blur", 10, in: 0...200)), "opacity": .number(55)])]
        }

    /// Outside in: a forward and a reverse sequence combined by `max`, so both ends go first.
    static let collapse = TextEffectEntry.make(
        "text.focus.collapse", "Focus Collapse", family: family, motion: .exit,
        summary: "The outer words soften and shrink away first, the collapse closing in on the centre.",
        parameters: [.duration(0.5), .stagger(60), .scalePercent(70, "End Scale"), .blur(12), .basedOn(1)]) { v in
            let units = v.units
            let forward = v.gesture(.exit, order: TextSequenceOrder.forward), backward = v.gesture(.exit, order: TextSequenceOrder.reverse)
            func outsideIn(_ name: String, _ curve: TextCurve, _ f: (TextGesture) -> TextGesture = { $0 }) -> [TextRangeSelector] {
                [f(forward).selector("\(name) From Start", curve), f(backward).selector("\(name) From End", curve, mode: TextSelectorMode.max)]
            }
            let scale = v.number("scalePercent", 70, in: 0...1000)
            return [
                .effect("Collapse", outsideIn("Collapse", .depart), grouping: units.grouping,
                        ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre), "blur": blur(v.number("blur", 12, in: 0...200))]),
                .effect("Fade", outsideIn("Fade", .fadeOut, { $0.window(0.4, 1) }), grouping: units.grouping, ["opacity": .number(0)]),
            ]
        }
}
