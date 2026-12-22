//
//  BatchFailures.swift
//  FamilyConnect
//
//  What a batch of picked, dropped or shared items has to say about the
//  ones that could not be added: said ONCE, when the batch is over (#252).
//

import Foundation

/// The failures of one multi-item preparation: several photos or videos
/// picked at once, several files, a drop, a share of several items.
///
/// Said per item, a failure lasted only until the next item staged. `stage`
/// clears the composer's notice, as it must for an item that did land, so a
/// pick of four whose second could not be read ended with three chips and
/// nothing about the fourth (#137 audit, i6). Collected here and said when
/// the batch ends, it stays up until the person dismisses it.
struct BatchFailures {
    private var reasons: [String] = []

    /// One item could not be added, for the reason given.
    mutating func add(_ reason: String) {
        reasons.append(reason)
    }

    /// A reason that covers every item still to come, such as the cap of ten
    /// per message: counted once, however many items it turns away, so a
    /// share of twelve still says the cap's own sentence.
    mutating func addOnce(_ reason: String) {
        guard !reasons.contains(reason) else { return }
        reasons.append(reason)
    }

    /// What to say when the batch ends.
    ///
    /// Nothing when every item made it. The item's own reason when one did
    /// not, which is the sentence a single pick has always shown. A summary
    /// when several did not, because their reasons may differ and one of
    /// them alone would speak for all of them.
    var message: String? {
        switch reasons.count {
        case 0: nil
        case 1: reasons[0]
        default: String(localized: "Some items couldn't be added.")
        }
    }
}
