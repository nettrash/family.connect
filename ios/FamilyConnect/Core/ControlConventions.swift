//
//  ControlConventions.swift
//  FamilyConnect
//
//  Three conventions the stock controls do not keep by themselves (#256).
//

import SwiftUI

extension View {
    /// A list row's separator starts under this view — the title beside an
    /// avatar (i18).
    ///
    /// Left alone, a `List` starts the separator under the row's first
    /// `Text`, and on an avatar row that is the INITIALS inside the circle:
    /// the line began under the letters, moved with them ("AB" against
    /// "W"), and under a row with a picture, which has no text in its
    /// circle, it began under the title instead.
    func separatorStartsHere() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    /// The one action a setup form exists for, drawn as a button (i12):
    /// full width, prominent, and still a button while it is disabled.
    ///
    /// A plain `Button` in a `Form` is a row of tinted text, grey while it
    /// cannot be pressed, so the first screen a new family member saw had
    /// no visible way forward until every field was filled. The label
    /// fills the width, so the whole bar is the target; the row's own
    /// background and insets go, so the bar is the row.
    func primaryFormButton() -> some View {
        buttonStyle(.borderedProminent)
            .controlSize(.large)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
    }

    /// At least 44 × 44 points to touch, however small the words or the
    /// glyph drawn in it (i22) — the size Apple asks of every touch target.
    ///
    /// On a button's LABEL, which is what a button hit-tests: the space
    /// around a caption-size "Dismiss" becomes part of the button, and the
    /// words stay the size they are.
    func minimumTapTarget() -> some View {
        frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}
