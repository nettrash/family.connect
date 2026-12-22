//
//  MacNoteEditorSizingTests.swift
//  FamilyConnectTests
//
//  The Mac's note editor could grow taller than the screen (#252, #137
//  audit m18). A list of twenty lines, with the editor, the colours and the
//  preview, put Save below the bottom of a laptop's screen, and a sheet
//  cannot be resized. Its fields now scroll under a ceiling taken from the
//  board window, with the title and the buttons outside.
//
//  HOW A SHEET IS MEASURED HERE. A sheet takes its content's ideal height.
//  `fittingSize` asks for the same thing: on macOS 27.2 a probe of this shape
//  (a title, N fields under a 400pt ceiling, Save/Cancel) came to 156, 444
//  and 496pt for 2, 10 and 40 fields, both as a real sheet and through
//  `fittingSize`. A fixed proposal would not do: a `ScrollView` fills
//  whatever height it is offered, so it would measure every editor at the
//  ceiling.
//

#if os(macOS)

import AppKit
import SwiftUI
import Testing
@testable import FamilyConnect

@MainActor
struct MacNoteEditorSizingTests {

    private func height(of view: some View) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    @Test("fields taller than the ceiling scroll inside it")
    func tallFieldsStopAtTheCeiling() {
        let list = Color.clear.frame(width: 320, height: 1_100)
        #expect(height(of: list) >= 1_100, "the probe is not as tall as a twenty-line list")
        #expect(abs(height(of: list.scrollingFields(upTo: 400)) - 400) < 1)
    }

    @Test("fields that fit keep their own height, with no blank space under them")
    func shortFieldsKeepTheirHeight() {
        let note = Color.clear.frame(width: 320, height: 150)
        #expect(abs(height(of: note.scrollingFields(upTo: 400)) - 150) < 1)
    }

    @Test("the ceiling follows the board window, and never falls below the floor")
    func ceilingFollowsTheWindow() {
        // Before the window has been measured, and at its smallest.
        #expect(MacSheetSize.noteFields(in: .zero) == MacSheetSize.leastNoteFields)
        #expect(
            MacSheetSize.noteFields(in: CGSize(width: 480, height: 360))
                == MacSheetSize.leastNoteFields)

        // A laptop-sized window: the whole editor, at its tallest, leaves
        // the margin of the window in sight.
        let window = CGSize(width: 1_000, height: 800)
        let fields = MacSheetSize.noteFields(in: window)
        #expect(fields > MacSheetSize.leastNoteFields)
        #expect(
            fields + MacSheetSize.noteEditorChrome + MacSheetSize.noteEditorMargin
                == window.height)
    }
}

#endif
