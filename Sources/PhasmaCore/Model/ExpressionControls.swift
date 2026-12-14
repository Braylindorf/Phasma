// OWNER: lead (contract)
import Foundation

/// After Effects' Expression Controls: effects that do nothing but hold a value, so one control on a
/// null (or any layer) can drive many properties through expressions
/// (`thisComp.layer("Controller").effect("Slider Control")("Slider")`).
///
/// The type ids and parameter ids are stored in projects and are frozen. Controls work on every kind
/// of layer, including nulls and layers whose eye is off; they are `EffectKind.control`, so they are
/// left out of frame plans and audio plans and are never part of a content key themselves.
///
/// In an expression a control's parameter reads as: Slider and Angle a number (Angle in degrees),
/// Checkbox the number 1 or 0 (so `checkbox * 100` works), Point a two-element array in the layer's
/// own pixels, Color a four-element array (red, green, blue, alpha, each 0…1).
public enum ExpressionControls {
    public static let category = "Expression Controls"

    public static let slider = EffectDescriptor(id: "control.slider", name: "Slider Control", category: category, kind: .control,
                                                parameters: [.number("slider", "Slider", default: 0, slider: 0...100)])
    public static let angle = EffectDescriptor(id: "control.angle", name: "Angle Control", category: category, kind: .control,
                                               parameters: [.number("angle", "Angle", default: 0, unit: .degrees)])
    public static let checkbox = EffectDescriptor(id: "control.checkbox", name: "Checkbox Control", category: category, kind: .control,
                                                  parameters: [.toggle("checkbox", "Checkbox", default: false)])
    public static let point = EffectDescriptor(id: "control.point", name: "Point Control", category: category, kind: .control,
                                               parameters: [.vec2("point", "Point", default: Vec2(0, 0), unit: .pixels, spatial: true)])
    public static let color = EffectDescriptor(id: "control.color", name: "Color Control", category: category, kind: .control,
                                               parameters: [.color("color", "Color", default: .white)])

    public static let descriptors = [slider, angle, checkbox, point, color]

    /// Puts the controls in `EffectCatalog`. `EngineServices` calls it at start-up; safe to call again.
    public static func registerDescriptors() { EffectCatalog.register(descriptors) }
}
