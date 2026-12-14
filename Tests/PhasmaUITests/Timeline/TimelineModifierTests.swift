import AppKit
import Testing
@testable import PhasmaUI

@MainActor
@Suite struct TimelineModifierTests {
    @Test func modifiedKeysContinueUpTheResponderChain() throws {
        let harness = try TimelineHarness()
        for code: UInt16 in [116, 121, 123, 124, 125, 126] {
            let flags: [NSEvent.ModifierFlags] = code < 123 ? [.command] : [.option, .command]
            for modifiers in flags {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code))
                #expect(!harness.panel.handleKey(event))
            }
        }
    }
}
