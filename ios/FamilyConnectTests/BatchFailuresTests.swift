//
//  BatchFailuresTests.swift
//  FamilyConnectTests
//
//  A pick, drop or share of several items says what it could not add ONCE,
//  when the batch ends (#252). Said per item, the next item's `stage`
//  cleared it, and a pick of four that staged three said nothing about the
//  fourth.
//

import Foundation
import Testing
@testable import FamilyConnect

struct BatchFailuresTests {

    private static let summary = String(localized: "Some items couldn't be added.")

    @Test("a batch where every item landed says nothing")
    func nothingFailed() {
        #expect(BatchFailures().message == nil)
    }

    @Test("one failure says that item's own reason, as a single pick always has")
    func oneFailure() {
        var failures = BatchFailures()
        failures.add("Couldn't read that video.")
        #expect(failures.message == "Couldn't read that video.")
    }

    @Test("several failures say the summary rather than one reason for all of them")
    func severalFailures() {
        var failures = BatchFailures()
        failures.add("Couldn't read that video.")
        failures.add("That file is over the 100 MB limit.")
        #expect(failures.message == Self.summary)
    }

    @Test("two failures for the same reason are still two items")
    func sameReasonTwice() {
        var failures = BatchFailures()
        failures.add("Couldn't read that file.")
        failures.add("Couldn't read that file.")
        #expect(failures.message == Self.summary)
    }

    @Test("the cap is counted once however many items it turns away, and joins other failures")
    func capCountedOnce() {
        let cap = "You can attach up to 10 items."
        var failures = BatchFailures()
        failures.addOnce(cap)
        failures.addOnce(cap)
        #expect(failures.message == cap)

        failures.add("Couldn't read that file.")
        #expect(failures.message == Self.summary)
    }
}
