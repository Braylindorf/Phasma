// OWNER: Shell workstream (W8). Starts the app on the AppKit lifecycle so menus validate through the
// responder chain. `PhasmaLauncher.run()` is what main.swift calls. Diagnostics (`PHASMA_SNAPSHOT`,
// `PHASMA_SELFTEST`, `PHASMA_BENCH`) take over here when asked for; `PHASMA_APPEARANCE` forces the theme.
import AppKit
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import SwiftUI

public enum PhasmaLauncher {
    /// Runs the app until it quits. Call once from `main`.
    @MainActor public static func run() {
        _ = processStart
        LaunchStages.mark("process_to_main")
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        LaunchStages.mark("application")
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    /// When the process started, for launch-time measurements.
    nonisolated static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var controller: MainWindowController?
    private var pendingOpens: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchStages.mark("until_will_finish_launching")
        LaunchStages.measure("settings") { AppSettings.shared.apply() }
        LaunchStages.measure("main_menu") { NSApp.mainMenu = MainMenu.build() }
        TypingKeys.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchStages.mark("until_did_finish_launching")
        if Diagnostics.startIfRequested() { return }
        do {
            // Copies go to the system clipboard in a normal launch.
            PhasmaClipboard.shared = PhasmaClipboard(pasteboard: .general)
            let services = try LaunchStages.measure("engine_services") { try EngineServices() }
            let session = LaunchStages.measure("session") { EditorSession(services: services, usesAudioDevice: true) }
            let controller = LaunchStages.measure("window_and_workspace") { MainWindowController(session: session) }
            self.controller = controller
            AppSettings.shared.apply(to: session, autosave: controller.autosave)
            controller.window?.setFrameAutosaveName("PhasmaMainWindow")
            if controller.window?.setFrameUsingName("PhasmaMainWindow") != true { controller.window?.center() }
            LaunchStages.measure("first_layout") { controller.window?.contentView?.layoutSubtreeIfNeeded() }
            LaunchStages.measure("order_front") { controller.showWindow(nil) }
            LaunchStages.measure("first_display") { controller.window?.displayIfNeeded() }
            NSApp.activate()
            if !pendingOpens.isEmpty { open(pendingOpens); pendingOpens = [] } else { controller.offerUntitledRecovery() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Phasma can't start"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    /// Finder double-clicks and drops on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard controller != nil else { pendingOpens += urls; return }
        open(urls)
    }

    private func open(_ urls: [URL]) {
        guard let controller else { return }
        let projects = urls.filter { $0.pathExtension.lowercased() == ProjectFile.fileExtension }
        let media = urls.filter { $0.pathExtension.lowercased() != ProjectFile.fileExtension }
        if let project = projects.first { controller.open(project) }
        if !media.isEmpty { Task { await controller.session.importItems(media) } }
        controller.showWindow(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { controller?.showWindow(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller, controller.session.hasUnsavedChanges, !controller.discarded else { return .terminateNow }
        controller.confirmDiscard("Quit", onCancel: { NSApp.reply(toApplicationShouldTerminate: false) }) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

/// After Effects has single-key shortcuts (Space, J, K, B, N, P, S, R, T, A, U, the tools). AppKit offers
/// every key press to the menu bar before the focused view, so while a text field is being typed in,
/// plain keys go straight to it instead (pattern from Spectra's and Kinema's TypingKeys): typing in a
/// field never triggers a tool or a reveal.
@MainActor
enum TypingKeys {
    /// Installs the app's one event monitor (`WindowInput`), which hands every key press here.
    static func install() { WindowInput.install() }

    static func handle(_ event: NSEvent) -> NSEvent? {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let window = event.window ?? NSApp.keyWindow
        guard mods.isDisjoint(with: [.command, .control]), let responder = window?.firstResponder, isTextInput(responder) else { return event }
        responder.keyDown(with: event)
        return nil
    }

    static func isTextInput(_ responder: NSResponder) -> Bool {
        if let text = responder as? NSTextView { return text.isEditable }
        if let field = responder as? NSTextField { return field.isEditable }
        return (responder as? TypingResponder)?.isTyping ?? false
    }
}

/// A view that takes plain keys while someone types in it (the viewer's in-place text editing, W10's,
/// adopts this at the merge), so the menu bar's single-key shortcuts don't fire.
@MainActor
public protocol TypingResponder: AnyObject {
    var isTyping: Bool { get }
}
