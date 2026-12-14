// OWNER: Library workstream (T1). Exits: the everyday departures. Each starts from the plain text and
// is gone on the layer's last visible frame. Units leave slowly and accelerate away (`depart`);
// opacity runs out inside the last part of each unit's window, so a unit is still solid as it
// starts to move.
import Foundation

enum ExitEffects {
    static let all: [TextEffectEntry] = [fadeOut, fadeAway, slideOut, trapdoor, popOut, fallAway, spinOut, trackingOut, backspace,
                                         lineFold, lastWord]

    static let family = TextEffectFamily.exits

    /// Units become transparent over the last `share` of their window.
    static func fade(_ gesture: TextGesture, share: Double, to opacity: Double = 0, grouping: String) -> TextAnimator {
        .effect("Fade", [gesture.window(1 - share, 1).selector("Fade", .fadeOut)], grouping: grouping, ["opacity": .number(opacity)])
    }

    static let fadeOut = TextEffectEntry.make(
        "text.exit.fadeOut", "Fade Out", family: family, motion: .exit,
        summary: "Characters, words or lines fade away one after another.",
        parameters: [.duration(0.4), .stagger(50), .endOpacity(0), .basedOn(0), .order(0), .seed(1)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            return [.effect("Fade Out", [gesture.selector("Fade", .fadeOut)], grouping: units.grouping,
                            ["opacity": .number(v.number("endOpacity", 0, in: 0...100))])]
        }

    static let fadeAway = TextEffectEntry.make(
        "text.exit.fadeAway", "Fade Away", family: family, motion: .exit,
        summary: "Letters lift off a short way and fade out as they go.",
        parameters: [.duration(0.45), .stagger(45), .distance(0.4), .basedOn(0), .order(0), .seed(1)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            return [
                .effect("Lift", [gesture.selector("Lift", .depart)], grouping: units.grouping, ["positionEm": .vec2(Vec2(0, -v.distance))]),
                fade(gesture, share: 0.6, grouping: units.grouping),
            ]
        }

    static let slideOut = TextEffectEntry.make(
        "text.exit.slideOut", "Slide Out", family: family, motion: .exit,
        summary: "Words pull away to one side, accelerating as they go.",
        parameters: [.duration(0.45), .stagger(30), .direction(["To Left", "To Right", "Down", "Up"], 1), .distance(1),
                     .overshoot(0, "Anticipation"), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            let to = Vec2.side(v.choice("direction", 1, of: 4)) * v.distance
            let curve = v.overshoot > 0 ? TextCurve.depart(anticipation: v.overshoot) : .depart
            return [
                .effect("Slide", [gesture.selector("Slide", curve)], grouping: units.grouping, ["positionEm": .vec2(to)]),
                fade(gesture, share: 0.55, grouping: units.grouping),
            ]
        }

    static let trapdoor = TextEffectEntry.make(
        "text.exit.trapdoor", "Trapdoor", family: family, motion: .exit, clips: true,
        summary: "Starting from the last word, each word drops through the floor of its own line.",
        parameters: [.duration(0.5), .stagger(40), .distance(1.25), .basedOn(1), .order(1), .clipToLine(true)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            return [.effect("Trapdoor", [gesture.selector("Drop", .departHard)], grouping: units.grouping, clip: v.clipID,
                            ["positionEm": .vec2(Vec2(0, v.distance))])]
        }

    static let popOut = TextEffectEntry.make(
        "text.exit.popOut", "Pop Out", family: family, motion: .exit,
        summary: "Units swell for an instant, then collapse to nothing about their centres.",
        parameters: [.duration(0.4), .stagger(40), .scalePercent(0, "End Scale"), .overshoot(8, "Anticipation"), .basedOn(0), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            let scale = v.number("scalePercent", 0, in: 0...1000)
            return [
                .effect("Pop", [gesture.selector("Pop", .depart(anticipation: v.overshoot))], grouping: units.grouping,
                        ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)]),
                fade(gesture, share: 0.3, grouping: units.grouping),
            ]
        }

    /// Free fall (y = u²) with a random tip per letter (a frozen wiggly selector times the fall).
    static let fallAway = TextEffectEntry.make(
        "text.exit.fallAway", "Fall Away", family: family, motion: .exit,
        summary: "Letters drop away under gravity in a scattered order, tipping as they fall.",
        parameters: [.duration(0.5), .stagger(50), .distance(1.6), .rotation(35, "Tip"), .order(2), .seed(3)]) { v in
            let units = TextUnits.basedOn(0), gesture = v.gesture(.exit, units: units)
            return [
                .effect("Fall", [gesture.selector("Fall", .gravity)], ["positionEm": .vec2(Vec2(0, v.distance))]),
                .effect("Tip", [gesture.selector("Fall", .gravity), .scatter("Tip", units.unit, seed: v.seed + 17)],
                        ["rotation": .number(v.number("rotation", 35)), "anchorPointEm": .vec2(units.centre)]),
                fade(gesture, share: 0.45, grouping: units.grouping),
            ]
        }

    static let spinOut = TextEffectEntry.make(
        "text.exit.spinOut", "Spin Out", family: family, motion: .exit,
        summary: "Each letter turns away about its own centre, shrinking as it goes.",
        parameters: [.duration(0.45), .stagger(45), .rotation(120, "End Rotation"), .scalePercent(40, "End Scale"), .basedOn(0), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            let scale = v.number("scalePercent", 40, in: 0...1000)
            return [
                .effect("Spin", [gesture.selector("Spin", .depart)], grouping: units.grouping,
                        ["rotation": .number(v.number("rotation", 120)), "scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)]),
                fade(gesture, share: 0.5, grouping: units.grouping),
            ]
        }

    /// A long move on purpose (0.8 s): spacing that opens slowly, then faster, as the type goes.
    static let trackingOut = TextEffectEntry.make(
        "text.exit.trackingOut", "Tracking Out", family: family, motion: .exit,
        summary: "The letter spacing opens wide while the type fades away.",
        parameters: [.duration(0.8), .tracking(400, "End Tracking"), .stagger(20), .endOpacity(0), .blur(0), .basedOn(2)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            var open: [String: PropertyValue] = ["tracking": .number(v.number("tracking", 400, in: -500...3000))]
            let blur = v.number("blur", 0, in: 0...200)
            if blur > 0 { open["blur"] = .vec2(Vec2(blur, blur)) }
            return [
                .effect("Open Up", [gesture.selector("Open Up", .named(TextSequenceResponse.inOutCubic))], open),
                fade(gesture, share: 0.6, to: v.number("endOpacity", 0, in: 0...100), grouping: TextAnimatorGrouping.character),
            ]
        }

    /// Hard steps from the end (or a short fade per unit with Softness): text being deleted.
    static let backspace = TextEffectEntry.make(
        "text.exit.backspace", "Backspace", family: family, motion: .exit,
        summary: "Characters disappear one at a time from the end, like text being deleted.",
        parameters: [.duration(0.7), .softness(0), .basedOn(0), .order(1)]) { v in
            let units = v.units
            var gesture = v.gesture(.exit)
            gesture.spread = 100 - v.number("softness", 0, in: 0...90)
            return [.effect("Delete", [gesture.selector("Delete", .linear)], grouping: units.grouping, ["opacity": .number(0)])]
        }

    /// Two beats per unit in its own window: it flattens to a hairline, then the hairline closes.
    static let lineFold = TextEffectEntry.make(
        "text.exit.lineFold", "Line Fold", family: family, motion: .exit,
        summary: "Each line flattens into a bright hairline, which then closes to its centre and goes.",
        parameters: [.duration(0.5), .stagger(30), .scalePercent(6, "Hairline"), .basedOn(2)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            let hairline = v.number("scalePercent", 6, in: 0...100)
            return [
                .effect("Flatten", [gesture.window(0, 0.55).selector("Flatten", .departHard)], grouping: units.grouping,
                        ["scale": .vec2(Vec2(100, hairline)), "anchorPointEm": .vec2(Vec2(0, -0.35))]),
                .effect("Close", [gesture.window(0.5, 1).selector("Close", .departHard)], grouping: units.grouping,
                        ["scale": .vec2(Vec2(0, 100))]),
            ]
        }

    /// "The last word" is a manual sequence held at 0.1% in reverse order with hard steps: it
    /// selects exactly the final word of any text with two or more words. A two-beat exit (1 s).
    static let lastWord = TextEffectEntry.make(
        "text.exit.lastWord", "Last Word", family: family, motion: .exit, clips: true,
        summary: "Everything but the final word dims away; the last word holds a beat, then slips down out of its line.",
        parameters: [.duration(1), .endOpacity(15), .distance(1.25), .clipToLine(true)]) { v in
            let words = TextUnits.basedOn(1), whole = TextUnits.basedOn(2)
            var mask = TextRangeSelector.sequence(name: "Last Word", unit: .words,
                                                  timing: TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: MediaTime(seconds: 1)),
                                                  orderID: TextSequenceOrder.reverse, responseID: TextSequenceResponse.linear,
                                                  polarityID: TextSequencePolarity.apply, properties: ["progress": .number(0.1), "spread": .number(100)])
            let dim = TextGesture(anchorID: TextSequenceAnchor.layerOut, duration: v.duration * 0.55, offset: -v.duration * 0.45,
                                  spread: 50, unit: .words)
            let slip = TextGesture(anchorID: TextSequenceAnchor.layerOut, duration: v.duration * 0.4, offset: 0, spread: 0, unit: whole.unit)
            mask.modeID = TextSelectorMode.subtract
            let clipped = v.clipID == TextAnimatorClip.originalLine
            var only = mask
            only.modeID = TextSelectorMode.intersect
            return [
                .effect("Dim", [dim.selector("Dim", .fadeOut), mask], grouping: words.grouping,
                        ["opacity": .number(v.number("endOpacity", 15, in: 0...100))]),
                .effect("Slip", [slip.selector("Slip", .depart), only], grouping: words.grouping, clip: v.clipID,
                        ["positionEm": .vec2(Vec2(0, v.distance))]),
                // The dimmed words clear; a clipped last word leaves by slipping out of its line.
                .effect("Clear", clipped ? [slip.selector("Clear", .fadeOut), mask] : [slip.selector("Clear", .fadeOut)], ["opacity": .number(0)]),
            ]
        }
}
