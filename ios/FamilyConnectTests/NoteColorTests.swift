//
//  NoteColorTests.swift
//  FamilyConnectTests
//
//  #257 (m17): a note's colour swatch is read by its name. The phone's
//  swatches read the wire's "yellow" in English to everyone, and the Mac's
//  were unnamed circles.
//

import Foundation
import Testing
@testable import FamilyConnect

@Suite("A note colour's name, for VoiceOver and a tooltip (#257)")
struct NoteColorTests {

    @Test("Every colour in the palette has its own name")
    func everyColourIsNamed() {
        let names = NoteColor.palette.map(NoteColor.title)
        #expect(Set(names).count == NoteColor.palette.count)
        for (wire, name) in zip(NoteColor.palette, names) {
            #expect(!name.isEmpty, "\(wire) has no name")
        }
    }

    @Test("A colour from a newer server is read as itself")
    func unknownColourIsReadAsItself() {
        #expect(NoteColor.title("teal") == "teal")
    }
}
