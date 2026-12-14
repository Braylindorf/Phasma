// OWNER: Shell workstream (W8). The app's settings (Phasma ▸ Settings): general (default composition,
// still length), previews (resolution, the frame cache's memory budget), the media cache, audio output,
// appearance, and autosave. Kept in UserDefaults; applied to the engine where it has a knob.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import SwiftUI

public enum AppearanceChoice: String, CaseIterable, Sendable {
    case system, dark, light
    public var title: String { self == .system ? "Match System" : rawValue.capitalized }
}

@MainActor @Observable
public final class AppSettings {
    public static let shared = AppSettings()
    @ObservationIgnored let defaults: UserDefaults

    public var appearance: AppearanceChoice { didSet { save(); apply() } }
    /// The frame cache's budget in gigabytes (0 = chosen from physical memory).
    public var previewCacheGB: Double { didSet { save() } }
    /// The media disk cache's budget in gigabytes (0 = automatic).
    public var mediaCacheGB: Double { didSet { save() } }
    public var autosaveEnabled: Bool { didSet { save() } }
    public var autosaveMinutes: Double { didSet { save() } }
    public var defaultResolution: PreviewResolution { didSet { save() } }
    /// Mute previews by default.
    public var muteByDefault: Bool { didSet { save() } }
    /// View ▸ Show Playback Statistics: the live frame-rate readout in the status bar.
    public var showsPlaybackStatistics: Bool { didSet { save() } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: "phasma.appearance").flatMap(AppearanceChoice.init(rawValue:)) ?? .system
        previewCacheGB = defaults.object(forKey: "phasma.previewCacheGB") as? Double ?? 0
        mediaCacheGB = defaults.object(forKey: "phasma.mediaCacheGB") as? Double ?? 0
        autosaveEnabled = defaults.object(forKey: "phasma.autosave") as? Bool ?? true
        autosaveMinutes = defaults.object(forKey: "phasma.autosaveMinutes") as? Double ?? 5
        defaultResolution = defaults.string(forKey: "phasma.resolution").flatMap(PreviewResolution.init(rawValue:)) ?? .full
        muteByDefault = defaults.object(forKey: "phasma.mute") as? Bool ?? false
        showsPlaybackStatistics = defaults.object(forKey: "phasma.showsPlaybackStatistics") as? Bool ?? false
    }

    private func save() {
        defaults.set(appearance.rawValue, forKey: "phasma.appearance")
        defaults.set(previewCacheGB, forKey: "phasma.previewCacheGB")
        defaults.set(mediaCacheGB, forKey: "phasma.mediaCacheGB")
        defaults.set(autosaveEnabled, forKey: "phasma.autosave")
        defaults.set(autosaveMinutes, forKey: "phasma.autosaveMinutes")
        defaults.set(defaultResolution.rawValue, forKey: "phasma.resolution")
        defaults.set(muteByDefault, forKey: "phasma.mute")
        defaults.set(showsPlaybackStatistics, forKey: "phasma.showsPlaybackStatistics")
    }

    /// The appearance (`PHASMA_APPEARANCE` overrides it for diagnostics).
    public func apply() {
        switch ProcessInfo.processInfo.environment["PHASMA_APPEARANCE"]?.lowercased() ?? appearance.rawValue {
        case "dark": NSApp?.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp?.appearance = NSAppearance(named: .aqua)
        default: NSApp?.appearance = nil
        }
    }

    /// Hands the engine the budgets and preview choices.
    public func apply(to session: EditorSession, autosave: Autosave) {
        session.preview.cacheBudgetBytes = previewCacheGB > 0 ? Int64(previewCacheGB * 1_073_741_824) : nil
        session.services.media.setDiskCacheBudget(bytes: mediaCacheGB > 0 ? Int64(mediaCacheGB * 1_073_741_824) : nil)
        session.setPreviewResolution(defaultResolution)
        session.setMuted(muteByDefault)
        autosave.isEnabled = autosaveEnabled
        autosave.interval = autosaveMinutes * 60
        autosave.start()
    }

    static var physicalMemoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
}

struct SettingsView: View {
    @Bindable var settings: AppSettings
    let session: EditorSession
    let autosave: Autosave
    @State private var tab = "general"
    @State private var cacheUsage = MediaCacheUsage(memoryBytes: 0, diskBytes: 0)

    var body: some View {
        TabView(selection: $tab) {
            form {
                PanelRow(label: "Appearance", labelWidth: 160) {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppearanceChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                PanelRow(label: "Autosave", labelWidth: 160) {
                    Toggle("Save a recovery copy every", isOn: $settings.autosaveEnabled).toggleStyle(.checkbox)
                    Stepper("\(Int(settings.autosaveMinutes)) min", value: $settings.autosaveMinutes, in: 1...60).fixedSize()
                        .disabled(!settings.autosaveEnabled)
                }
                Text("Autosave never replaces your saved file: the copy is kept inside the project and offered back after a crash.")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
            .tabItem { Text("General") }.tag("general")
            form {
                PanelRow(label: "Default resolution", labelWidth: 160) {
                    Picker("Resolution", selection: $settings.defaultResolution) {
                        ForEach(PreviewResolution.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                PanelRow(label: "Preview memory", labelWidth: 160) {
                    Slider(value: $settings.previewCacheGB, in: 0...max(AppSettings.physicalMemoryGB * 0.75, 1), step: 0.5).frame(width: 180)
                    Text(settings.previewCacheGB == 0 ? "Automatic" : "\(Format.number(settings.previewCacheGB)) GB").font(Theme.textData)
                }
                Text("How much memory RAM previews may use. Automatic picks a share of this Mac's \(Int(AppSettings.physicalMemoryGB.rounded())) GB.")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
            .tabItem { Text("Previews") }.tag("previews")
            form {
                PanelRow(label: "Disk cache", labelWidth: 160) {
                    Slider(value: $settings.mediaCacheGB, in: 0...200, step: 5).frame(width: 180)
                    Text(settings.mediaCacheGB == 0 ? "Automatic" : "\(Int(settings.mediaCacheGB)) GB").font(Theme.textData)
                }
                PanelRow(label: "In use", labelWidth: 160) {
                    Text("\(Format.bytes(cacheUsage.diskBytes).isEmpty ? "Nothing" : Format.bytes(cacheUsage.diskBytes)) on disk, \(Format.bytes(cacheUsage.memoryBytes).isEmpty ? "nothing" : Format.bytes(cacheUsage.memoryBytes)) in memory")
                        .font(Theme.textData)
                    Button("Empty Cache") {
                        try? session.services.media.clearCaches()
                        cacheUsage = session.services.media.cacheUsage
                    }
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                }
                Button("Show Cache in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.services.media.cacheLocation]) }
                    .buttonStyle(PhasmaButtonStyle(.ghost))
            }
            .tabItem { Text("Media Cache") }.tag("media")
            form {
                PanelRow(label: "Preview sound", labelWidth: 160) {
                    Toggle("Mute when previewing", isOn: $settings.muteByDefault).toggleStyle(.checkbox)
                }
                Text("Sound plays through the system's output device.").font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
            .tabItem { Text("Audio") }.tag("audio")
        }
        .padding(Theme.space4)
        .frame(minWidth: 520, minHeight: 300)
        .onAppear { cacheUsage = session.services.media.cacheUsage }
        .onDisappear { settings.apply(to: session, autosave: autosave) }
    }

    private func form<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.space3) { content(); Spacer() }
            .padding(Theme.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Help ▸ Keyboard Shortcuts: every shortcut of the menu bar, by menu, searchable.
struct ShortcutsView: View {
    let entries: [MainMenu.ShortcutEntry]
    @State private var search = ""

    var body: some View {
        let shown = entries.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.menu.localizedCaseInsensitiveContains(search) }
        let menus = Dictionary(grouping: shown, by: { $0.menu.components(separatedBy: " ▸ ").first ?? $0.menu })
        let order = ["File", "Edit", "Composition", "Layer", "Effect", "Animation", "View", "Window", "Help", "Phasma"]
        VStack(spacing: 0) {
            SearchField(text: $search, prompt: "Search shortcuts").padding(Theme.space3)
            HLine()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.space4) {
                    ForEach(menus.keys.sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }, id: \.self) { menu in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(menu).font(Theme.textHeading)
                            ForEach(menus[menu] ?? [], id: \.self) { entry in
                                HStack {
                                    Text(entry.title).font(Theme.textBody)
                                    if entry.menu.contains("▸") {
                                        Text(entry.menu.components(separatedBy: " ▸ ").dropFirst().joined(separator: " ▸ "))
                                            .font(Theme.textLabel).foregroundStyle(Theme.muted)
                                    }
                                    Spacer()
                                    Text(entry.shortcut).font(Theme.textData).foregroundStyle(Theme.fg)
                                }
                                .frame(height: 22)
                            }
                        }
                    }
                }
                .padding(Theme.space4)
            }
        }
        .frame(minWidth: 480, minHeight: 400)
        .background(Theme.surface)
    }
}
