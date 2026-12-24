//
//  SecondaryClick.swift
//  FamilyConnect
//
//  An iPad pointer's secondary click as a SwiftUI gesture (#256, i21).
//

#if os(iOS)
import SwiftUI
import UIKit

/// A trackpad's or a mouse's secondary click — and only that: a finger, a
/// pencil and a primary click never reach it, so it takes nothing from the
/// taps and the press it sits beside.
///
/// A message opened its menu on a press and hold alone, so on an iPad with
/// a trackpad a right-click on it did nothing, while the send slot beside
/// it already answered one (`RecordSendControl.secondaryClick`, S8.2). The
/// same recogniser, with the same two numbers, through SwiftUI's own bridge
/// to UIKit gestures — which needs iOS 18; on iOS 17 the press still works.
@available(iOS 18.0, *)
struct SecondaryClickGesture: UIGestureRecognizerRepresentable {
    let action: () -> Void

    /// The recogniser, configured. Its own function so a test can read the
    /// configuration, which is the whole of what makes it right.
    static func recognizer() -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.buttonMaskRequired = .secondary
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        return recognizer
    }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        Self.recognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }
}

extension View {
    /// `action` on a pointer's secondary click, where iOS can say so (iOS 18
    /// and later); nothing on iOS 17.
    @ViewBuilder
    func onSecondaryClick(perform action: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            gesture(SecondaryClickGesture(action: action))
        } else {
            self
        }
    }
}
#endif
