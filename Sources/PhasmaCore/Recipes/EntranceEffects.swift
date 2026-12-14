// OWNER: Library workstream (T1). Entrances: the everyday arrivals. Each runs from the layer's in
// point and comes to rest exactly on the plain text. Travel and scale land on `TextCurve.arrive` (or
// the overshoot family when the effect has an Overshoot); opacity finishes inside the first part of
// each unit's own window (`TextGesture.window`), so a unit is solid before it settles.
import Foundation

enum EntranceEffects {
    static let all: [TextEffectEntry] = [fadeIn, fadeUp, slideIn, baselineRise, popIn, dropIn, spinIn, trackingIn, typewriter, assemble]

    static let family = TextEffectFamily.entrances

    /// Units become opaque over the first `share` of their window.
    static func fade(_ gesture: TextGesture, share: Double, from opacity: Double = 0, grouping: String) -> TextAnimator {
        .effect("Fade", [gesture.window(0, share).selector("Fade", .fade)], grouping: grouping, ["opacity": .number(opacity)])
    }

    static let fadeIn = TextEffectEntry.make(
        "text.entrance.fadeIn", "Fade In", family: family, motion: .entrance,
        summary: "Characters, words or lines fade up from transparent one after another.",
        parameters: [.duration(0.6), .stagger(50), .startOpacity(0), .basedOn(0), .order(0), .seed(1)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [.effect("Fade In", [gesture.selector("Fade", .fade)], grouping: units.grouping,
                            ["opacity": .number(v.number("startOpacity", 0, in: 0...100))])]
        }

    static let fadeUp = TextEffectEntry.make(
        "text.entrance.fadeUp", "Fade Up", family: family, motion: .entrance,
        summary: "Letters lift a short way into place as they fade in, decelerating hard onto the baseline.",
        parameters: [.duration(0.7), .stagger(45), .distance(0.4), .basedOn(0), .order(0), .seed(1)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [
                .effect("Lift", [gesture.selector("Lift", .arrive)], grouping: units.grouping, ["positionEm": .vec2(Vec2(0, v.distance))]),
                fade(gesture, share: 0.55, grouping: units.grouping),
            ]
        }

    static let slideIn = TextEffectEntry.make(
        "text.entrance.slideIn", "Slide In", family: family, motion: .entrance,
        summary: "Words glide in from one side and brake hard into place.",
        parameters: [.duration(0.7), .stagger(30), .direction(["From Left", "From Right", "From Below", "From Above"], 0),
                     .distance(1), .overshoot(0), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let from = Vec2.side(v.choice("direction", 0, of: 4)) * v.distance
            return [
                .effect("Slide", [gesture.selector("Slide", .arrive(overshoot: v.overshoot))], grouping: units.grouping, ["positionEm": .vec2(from)]),
                fade(gesture, share: 0.45, grouping: units.grouping),
            ]
        }

    /// One animator (the contract's sample id): a clipped rise has nothing to fade.
    static let baselineRise = TextEffectEntry.make(
        "text.entrance.baselineRise", "Baseline Rise", family: family, motion: .entrance, clips: true,
        summary: "Words rise into place from inside their own line and stop crisply on the baseline.",
        parameters: [.duration(0.7), .stagger(40), .distance(1.25), .basedOn(1), .order(0), .clipToLine(true)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            return [.effect("Baseline Rise", [gesture.selector("Rise", .arrive)], grouping: units.grouping, clip: v.clipID,
                            ["positionEm": .vec2(Vec2(0, v.distance))])]
        }

    static let popIn = TextEffectEntry.make(
        "text.entrance.popIn", "Pop In", family: family, motion: .entrance,
        summary: "Units grow from nothing about their centres and land with a small, quick overshoot.",
        parameters: [.duration(0.7), .stagger(40), .scalePercent(0, "Start Scale"), .overshoot(8), .basedOn(0), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let scale = v.number("scalePercent", 0, in: 0...1000)
            return [
                .effect("Pop", [gesture.selector("Pop", .arrive(overshoot: v.overshoot))], grouping: units.grouping,
                        ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)]),
                fade(gesture, share: 0.3, grouping: units.grouping),
            ]
        }

    /// A fall under gravity (y = u²) to a contact at `c` of the window, then one bounce: up against
    /// gravity and down again, each half of the rest. A ball that keeps `e` of its speed rebounds
    /// e² of the fall and is in the air 2e of the fall's time, so `c = 1 / (1 + 2e)` with e = √bounce.
    static let dropIn = TextEffectEntry.make(
        "text.entrance.dropIn", "Drop In", family: family, motion: .entrance,
        summary: "Letters fall onto the baseline under gravity and bounce once before they settle.",
        parameters: [.duration(0.8), .stagger(45), .distance(0.6, "Height (em)"), .bounce(18), .basedOn(0), .order(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let bounce = v.number("bounce", 18, in: 0...60) / 100
            let e = bounce.squareRoot()
            let contact = 1 / (1 + 2 * e), apex = (1 + contact) / 2
            var animators: [TextAnimator] = [
                .effect("Fall", [gesture.window(0, contact).selector("Fall", .gravity)], grouping: units.grouping,
                        ["positionEm": .vec2(Vec2(0, -v.distance))]),
                // Solid by a third of the fall, so a line dropping past the one above is see-through only briefly.
                fade(gesture, share: contact * 0.35, grouping: units.grouping),
            ]
            if bounce > 0 {
                let up = gesture.window(contact, apex).selector("Rebound", .rebound, polarity: TextSequencePolarity.apply)
                let down = gesture.window(apex, 1).selector("Land", .gravity, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.subtract)
                animators.append(.effect("Bounce", [up, down], grouping: units.grouping, ["positionEm": .vec2(Vec2(0, -v.distance * bounce))]))
            }
            return animators
        }

    static let spinIn = TextEffectEntry.make(
        "text.entrance.spinIn", "Spin In", family: family, motion: .entrance,
        summary: "Each letter turns into place about its own centre, growing as it comes, and settles square.",
        parameters: [.duration(0.8), .stagger(35), .rotation(-120, "Start Rotation"), .scalePercent(40, "Start Scale"), .overshoot(5), .basedOn(0)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            let scale = v.number("scalePercent", 40, in: 0...1000)
            return [
                .effect("Spin", [gesture.selector("Spin", .arrive(overshoot: v.overshoot))], grouping: units.grouping,
                        ["rotation": .number(v.number("rotation", -120)), "scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)]),
                fade(gesture, share: 0.4, grouping: units.grouping),
            ]
        }

    /// A long move on purpose (1.2 s): spacing that closes in a glide reads as a title settling.
    static let trackingIn = TextEffectEntry.make(
        "text.entrance.trackingIn", "Tracking In", family: family, motion: .entrance,
        summary: "Widely spaced type draws together into its set width, fading and coming into focus.",
        parameters: [.duration(1.2), .tracking(500, "Start Tracking"), .stagger(20), .startOpacity(0), .blur(0), .basedOn(2)]) { v in
            let units = v.units, gesture = v.gesture(.entrance)
            var close: [String: PropertyValue] = ["tracking": .number(v.number("tracking", 500, in: -500...3000))]
            let blur = v.number("blur", 0, in: 0...200)
            if blur > 0 { close["blur"] = .vec2(Vec2(blur, blur)) }
            return [
                .effect("Close Up", [gesture.selector("Close Up", .glide)], close),
                fade(gesture, share: 0.45, from: v.number("startOpacity", 0, in: 0...100), grouping: TextAnimatorGrouping.character),
            ]
        }

    /// Hard steps (spread 100: each unit switches on when the clock reaches it) or, with Softness, a
    /// short fade per unit. Typing speed is the duration: 1.2 s by default, an exception on purpose.
    static let typewriter = TextEffectEntry.make(
        "text.entrance.typewriter", "Typewriter", family: family, motion: .entrance,
        summary: "Characters appear one at a time in reading order, with a hard cut or a short fade.",
        parameters: [.duration(1.2), .softness(0), .delay(0), .basedOn(0)]) { v in
            let units = v.units
            var gesture = v.gesture(.entrance, order: TextSequenceOrder.forward)
            gesture.spread = 100 - v.number("softness", 0, in: 0...90)
            return [.effect("Type", [gesture.selector("Type", .linear)], grouping: units.grouping, ["opacity": .number(0)])]
        }

    /// Each letter's direction comes from frozen wiggly selectors (a signed random amount per letter)
    /// multiplied into the arrival, so letters come from either side on shallow diagonals.
    static let assemble = TextEffectEntry.make(
        "text.entrance.assemble", "Assemble", family: family, motion: .entrance,
        summary: "Letters converge from scattered diagonals in a shuffled order and lock into the line.",
        parameters: [.duration(0.8), .stagger(35), .distance(1.6), .rotation(30, "Scatter Rotation"), .seed(7)]) { v in
            let units = TextUnits.basedOn(0)
            let gesture = v.gesture(.entrance, units: units, order: TextSequenceOrder.seeded)
            let d = v.distance, seed = v.seed
            return [
                .effect("Converge", [gesture.selector("Arrive", .arrive), .scatter("Direction", units.unit, seed: seed + 11)],
                        ["positionEm": .vec2(Vec2(d, -0.3 * d))]),
                .effect("Tilt", [gesture.selector("Arrive", .arrive), .scatter("Tilt", units.unit, seed: seed + 23)],
                        ["rotation": .number(v.number("rotation", 30)), "anchorPointEm": .vec2(units.centre)]),
                fade(gesture, share: 0.45, grouping: units.grouping),
            ]
        }
}
