// OWNER: Shell workstream (W8). The app's one pasteboard vocabulary. Drags: what the Project panel, the
// Effects & Presets panel and the Effect Controls put on a drag pasteboard, and what the timeline, the
// viewer and the panels accept (one pasteboard item per dragged thing). Copies: what Edit ▸ Copy puts on
// the clipboard — layers, keyframes, effects, masks or whole properties — read back by Paste. The
// timeline (W9) and the viewer (W10) adopt these at the merge: read a drop with `contents(of:)`, never by
// parsing the data yourself.
import AppKit
import Foundation
import PhasmaCore

public nonisolated enum PhasmaPasteboard {
    // MARK: Drag types

    /// A project item: an asset. Data: the asset id as a UUID string.
    public static let asset = NSPasteboard.PasteboardType("com.bsuite.phasma.asset")
    /// A composition from the Project panel. Data: the composition id as a UUID string.
    public static let composition = NSPasteboard.PasteboardType("com.bsuite.phasma.composition")
    /// A project folder (moved within the Project panel). Data: the folder id as a UUID string.
    public static let folder = NSPasteboard.PasteboardType("com.bsuite.phasma.folder")
    /// An effect from Effects & Presets. Data: the `EffectDescriptor.id` as UTF-8.
    public static let effect = NSPasteboard.PasteboardType("com.bsuite.phasma.effect")
    /// An animation preset from Effects & Presets. Data: the preset id as a UUID string.
    public static let preset = NSPasteboard.PasteboardType("com.bsuite.phasma.preset")
    /// An effect being reordered in the Effect Controls. Data: the effect instance id as a UUID string.
    public static let effectInstance = NSPasteboard.PasteboardType("com.bsuite.phasma.effect-instance")

    // MARK: Clipboard types (data: JSON)

    /// Copied layers: `LayerClipboard`.
    public static let layers = NSPasteboard.PasteboardType("com.bsuite.phasma.layers")
    /// Copied keyframes: the keyframe clipboard (tracks of keys with relative times).
    public static let keyframes = NSPasteboard.PasteboardType("com.bsuite.phasma.keyframes")
    /// Copied effects: `[EffectInstance]`.
    public static let effects = NSPasteboard.PasteboardType("com.bsuite.phasma.effects")
    /// Copied masks: `[Mask]`.
    public static let masks = NSPasteboard.PasteboardType("com.bsuite.phasma.masks")
    /// Copied whole properties (value, keys and expression): `PropertyClipboard`.
    public static let properties = NSPasteboard.PasteboardType("com.bsuite.phasma.properties")

    /// Every type the panels drag, for `registerForDraggedTypes`.
    public static let dragTypes: [NSPasteboard.PasteboardType] = [asset, composition, folder, effect, preset, effectInstance, .fileURL]

    /// Copied layers with the composition they came from (so a paste into the same composition puts
    /// them above their originals, as After Effects does).
    public struct LayerClipboard: Codable, Hashable, Sendable {
        public var compositionID: UUID?
        /// Top first.
        public var layers: [Layer]
        public init(compositionID: UUID?, layers: [Layer]) {
            self.compositionID = compositionID
            self.layers = layers
        }
    }

    /// Copied whole properties of one layer, by path.
    public struct PropertyClipboard: Codable, Hashable, Sendable {
        public var properties: [PropertyPath: AnimatedProperty]
        public init(properties: [PropertyPath: AnimatedProperty]) { self.properties = properties }
    }

    /// Everything a drag carries, read once per drop.
    public struct Contents: Hashable, Sendable {
        public var assets: [UUID] = []
        public var compositions: [UUID] = []
        public var folders: [UUID] = []
        public var effects: [String] = []
        public var presets: [UUID] = []
        public var effectInstances: [UUID] = []
        /// Files from the Finder.
        public var files: [URL] = []

        public init(assets: [UUID] = [], compositions: [UUID] = [], folders: [UUID] = [], effects: [String] = [], presets: [UUID] = [],
                    effectInstances: [UUID] = [], files: [URL] = []) {
            self.assets = assets
            self.compositions = compositions
            self.folders = folders
            self.effects = effects
            self.presets = presets
            self.effectInstances = effectInstances
            self.files = files
        }

        public var isEmpty: Bool {
            assets.isEmpty && compositions.isEmpty && folders.isEmpty && effects.isEmpty && presets.isEmpty && effectInstances.isEmpty && files.isEmpty
        }
        /// Things that become layers (footage and compositions).
        public var makesLayers: Bool { !assets.isEmpty || !compositions.isEmpty }
        /// Things that apply to a layer (effects, text animations and presets).
        public var appliesToLayer: Bool { !effects.isEmpty || !presets.isEmpty }
    }

    /// What `pasteboard` carries.
    public static func contents(of pasteboard: NSPasteboard) -> Contents {
        let items = pasteboard.pasteboardItems ?? []
        func ids(_ type: NSPasteboard.PasteboardType) -> [UUID] { items.compactMap { $0.string(forType: type).flatMap(UUID.init(uuidString:)) } }
        return Contents(assets: ids(asset), compositions: ids(composition), folders: ids(folder),
                        effects: items.compactMap { $0.string(forType: effect) }, presets: ids(preset), effectInstances: ids(effectInstance),
                        files: pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
    }

    /// Puts `contents` on `pasteboard`, one item per thing (tests and the self-test build drops this way).
    public static func write(_ contents: Contents, to pasteboard: NSPasteboard) {
        var items: [NSPasteboardItem] = []
        func add(_ value: String, _ type: NSPasteboard.PasteboardType) {
            let item = NSPasteboardItem()
            item.setString(value, forType: type)
            items.append(item)
        }
        contents.assets.forEach { add($0.uuidString, asset) }
        contents.compositions.forEach { add($0.uuidString, composition) }
        contents.folders.forEach { add($0.uuidString, folder) }
        contents.effects.forEach { add($0, effect) }
        contents.presets.forEach { add($0.uuidString, preset) }
        contents.effectInstances.forEach { add($0.uuidString, effectInstance) }
        pasteboard.clearContents()
        pasteboard.writeObjects(items + contents.files.map { $0 as NSURL })
    }

    /// An item provider for SwiftUI's `onDrag`, carrying `value` as `type`.
    public static func itemProvider(_ type: NSPasteboard.PasteboardType, _ value: String) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(value.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    // MARK: Clipboard

    /// Puts a copy of `value` on `pasteboard` as `type`, replacing what was there.
    public static func copy<T: Encodable>(_ value: T, as type: NSPasteboard.PasteboardType, to pasteboard: NSPasteboard) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        pasteboard.declareTypes([type], owner: nil)
        pasteboard.setData(data, forType: type)
    }

    /// The value of `type` on `pasteboard`, if that's what it holds.
    public static func read<T: Decodable>(_ type: NSPasteboard.PasteboardType, as: T.Type, from pasteboard: NSPasteboard) -> T? {
        guard let data = pasteboard.data(forType: type) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Which of the clipboard types `pasteboard` holds, most specific first.
    public static func clipboardKind(of pasteboard: NSPasteboard) -> NSPasteboard.PasteboardType? {
        let types = Set(pasteboard.types ?? [])
        return [keyframes, effects, masks, properties, layers].first(where: types.contains)
    }
}

/// Where Copy and Paste go. A normal launch uses the system clipboard; tests and the self-test use a
/// private pasteboard so they never touch what the person copied.
@MainActor
public final class PhasmaClipboard {
    public let pasteboard: NSPasteboard
    public init(pasteboard: NSPasteboard = NSPasteboard(name: NSPasteboard.Name("com.bsuite.phasma.private.\(UUID().uuidString)"))) {
        self.pasteboard = pasteboard
    }

    /// The clipboard every command uses.
    public static var shared = PhasmaClipboard()
}
