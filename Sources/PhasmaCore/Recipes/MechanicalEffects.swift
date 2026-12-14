// OWNER: Library workstream (T1). Mechanical: hinges, stamps, slots and clicks — hard stops and small,
// precise rebounds. Hinges keep the baseline pivot on purpose (it is the hinge).
import Foundation

enum MechanicalEffects {
    static let all: [TextEffectEntry] = [hinge, hingeDown, pressFit, guillotine, stamp, registerShift, ratchet]

    static let family = TextEffectFamily.mechanical

    static let hinge = TextEffectEntry.make(
        "text.mechanical.hinge", "Hinge Up", family: family, motion: .entrance,
        summary: "Words flip up from their baseline like hinged plates and lock flat with a small rebound.",
        parameters: [.duration(0.7), .stagger(40), .overshoot(8, "Rebound"), .basedOn(1), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [
                .effect("Hinge", [gesture.selector("Hinge", .arrive(overshoot: v.overshoot))], grouping: units.grouping, ["scale": .vec2(Vec2(100, 0))]),
                EntranceEffects.fade(gesture, share: 0.3, grouping: units.grouping),
            ]
        }

    static let hingeDown = TextEffectEntry.make(
        "text.mechanical.hingeDown", "Hinge Down", family: family, motion: .exit,
        summary: "Words fold down flat onto their baseline, one after another, and are gone.",
        parameters: [.duration(0.45), .stagger(40), .basedOn(1), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.exit)
            return [
                .effect("Fold", [gesture.selector("Fold", .departHard)], grouping: units.grouping, ["scale": .vec2(Vec2(100, 0))]),
                ExitEffects.fade(gesture, share: 0.25, grouping: units.grouping),
            ]
        }

    /// Tall and narrow at the start (the width gives back what the height takes), springing back.
    static let pressFit = TextEffectEntry.make(
        "text.mechanical.pressFit", "Press Fit", family: family, motion: .entrance,
        summary: "Tall, narrow letters snap back to their true proportions with one firm wobble.",
        parameters: [.duration(0.7), .stagger(45), .scalePercent(190, "Start Height"), .overshoot(10, "Wobble"), .basedOn(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let height = v.number("scalePercent", 190, in: 0...1000)
            let width = max(100 - (height - 100) * 0.72, 10)
            return [
                .effect("Press", [gesture.selector("Press", .arrive(overshoot: v.overshoot))], grouping: units.grouping,
                        ["scale": .vec2(Vec2(width, height)), "anchorPointEm": .vec2(Vec2(units.centre.x, 0))]),
                EntranceEffects.fade(gesture, share: 0.3, grouping: units.grouping),
            ]
        }

    /// Constant speed into a dead stop, on purpose: a blade, not a landing.
    static let guillotine = TextEffectEntry.make(
        "text.mechanical.guillotine", "Guillotine", family: family, motion: .entrance, clips: true,
        summary: "Each line drops into its own slot at full speed and stops dead, the next already falling.",
        parameters: [.duration(0.6), .stagger(45), .distance(1.35), .basedOn(2), .clipToLine(true)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [.effect("Drop", [gesture.selector("Drop", .linear)], grouping: units.grouping, clip: v.clipID,
                            ["positionEm": .vec2(Vec2(0, -v.distance))])]
        }

    /// An impact: the word comes down accelerating (y = u², like a fall) over the first 40% of its
    /// window, then squashes below its size by Squash (percent of the travel) and recovers.
    static let stamp = TextEffectEntry.make(
        "text.mechanical.stamp", "Rubber Stamp", family: family, motion: .entrance,
        summary: "Each word slams down from oversized and soft, squashes a touch below its size and springs back.",
        parameters: [.duration(0.6), .stagger(45), .scalePercent(220, "Start Scale"), .blur(5), .overshoot(6, "Squash"), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let scale = v.number("scalePercent", 220, in: 0...1000), radius = v.number("blur", 5, in: 0...200)
            let impact = 0.4, squash = 100 - v.overshoot * (scale - 100)
            return [
                .effect("Stamp", [gesture.window(0, impact).selector("Stamp", .gravity)], grouping: units.grouping,
                        ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)]),
                .effect("Squash", EmphasisEffects.bump(gesture.window(impact, 1), peak: 0.25, up: .named(TextSequenceResponse.outCubic)),
                        grouping: units.grouping, ["scale": .vec2(Vec2(squash, squash)), "anchorPointEm": .vec2(units.centre)]),
                .effect("Focus", [gesture.window(0, impact).selector("Focus", .gravity)], grouping: units.grouping,
                        ["blur": .vec2(Vec2(radius, radius))]),
                EntranceEffects.fade(gesture, share: 0.2, grouping: units.grouping),
            ]
        }

    /// Two clocks in each unit's window: the slide lands first, then the shear snaps upright past
    /// vertical and back.
    static let registerShift = TextEffectEntry.make(
        "text.mechanical.registerShift", "Register Shift", family: family, motion: .entrance,
        summary: "Lines slide in sheared like a misfed plate, land in register, then snap upright.",
        parameters: [.duration(0.7), .stagger(30), .distance(0.9), .skew(24), .basedOn(2)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [
                .effect("Slide", [gesture.window(0, 0.6).selector("Slide", .arrive)], grouping: units.grouping,
                        ["positionEm": .vec2(Vec2(-v.distance, 0))]),
                .effect("Straighten", [gesture.window(0.4, 1).selector("Straighten", .arrive(overshoot: 0.12))], grouping: units.grouping,
                        ["skew": .number(v.number("skew", 24, in: -70...70))]),
                EntranceEffects.fade(gesture, share: 0.3, grouping: units.grouping),
            ]
        }

    /// Two hard clicks in each unit's window, the first long, the second short; words come from the
    /// right in reading order, so a moving word never crosses one that has landed.
    static let ratchet = TextEffectEntry.make(
        "text.mechanical.ratchet", "Ratchet", family: family, motion: .entrance,
        summary: "Each word advances into place in two hard clicks, a long one then a short one.",
        parameters: [.duration(0.7), .stagger(40), .distance(0.9), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let click = TextCurve.named(TextSequenceResponse.outExpo)
            return [
                .effect("First Click", [gesture.window(0, 0.38).selector("First Click", click)], grouping: units.grouping,
                        ["positionEm": .vec2(Vec2(v.distance * 0.82, 0))]),
                .effect("Second Click", [gesture.window(0.5, 0.8).selector("Second Click", click)], grouping: units.grouping,
                        ["positionEm": .vec2(Vec2(v.distance * 0.18, 0))]),
                EntranceEffects.fade(gesture, share: 0.25, grouping: units.grouping),
            ]
        }
}
