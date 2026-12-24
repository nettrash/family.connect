//
//  SecondaryClickTests.swift
//  FamilyConnectTests
//
//  #256 (i21): a message opens its menu on an iPad pointer's secondary
//  click, through the same recogniser the send slot uses — and that
//  recogniser takes ONLY a pointer's secondary button, so no tap, double
//  tap or press beside it is taken away.
//

#if os(iOS)
import Testing
import UIKit
@testable import FamilyConnect

@MainActor
@Suite("A message's right-click is a pointer's secondary button only (#256)")
struct SecondaryClickTests {

    @Test func onlyAPointersSecondaryButton() throws {
        guard #available(iOS 18.0, *) else { return }
        let recognizer = SecondaryClickGesture.recognizer()
        #expect(recognizer.buttonMaskRequired == .secondary)
        #expect(recognizer.allowedTouchTypes.map(\.intValue) == [UITouch.TouchType.indirectPointer.rawValue])
        #expect(recognizer.numberOfTapsRequired == 1)
    }

    /// The same two numbers as the send slot's (S8.2), so the two right-
    /// clicks in one conversation cannot come to differ.
    @Test func theSameAsTheSendSlot() throws {
        guard #available(iOS 18.0, *) else { return }
        let bubble = SecondaryClickGesture.recognizer()
        let slot = RecordSendControl().secondaryClick
        #expect(bubble.buttonMaskRequired == slot.buttonMaskRequired)
        #expect(bubble.allowedTouchTypes == slot.allowedTouchTypes)
    }
}
#endif
