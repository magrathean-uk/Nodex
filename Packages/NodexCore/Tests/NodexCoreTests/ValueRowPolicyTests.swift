import Foundation
import Testing

@testable import NodexCore

struct ValueRowPolicyTests {
    @Test func technicalValuesAreNotCounters() {
        for v in ["192.0.2.10", "2001:db8::1", "/var/lib/example/data", "demo-app@host.service", "a_b", "fe80::1", "6.8.0-45-generic", "host.example.test"] {
            #expect(ValueRowPolicy.classify(v) == .technical, "\(v)")
            #expect(!ValueRowPolicy.usesNumericTransition(v))
        }
    }

    @Test func figuresRollButStatusTextDoesNot() {
        for v in ["42%", "1.5 MB", "1.5 MB/s", "14:30", "12", "-3 dB"] {
            #expect(ValueRowPolicy.classify(v) == .number, "\(v)")
            #expect(ValueRowPolicy.usesNumericTransition(v), "\(v)")
        }
        for v in ["Yes", "Active", "running", "", "—", "Ubuntu 24.04", "nginx.service"] {
            #expect(!ValueRowPolicy.usesNumericTransition(v), "\(v)")
        }
    }

    @Test func pluralsAndNumbersFollowLocale() {
        let de = Locale(identifier: "de_DE")
        #expect(ValueRowPolicy.moreExceptions(1, locale: de) == "1 more exception in this view")
        #expect(ValueRowPolicy.moreExceptions(1200, locale: de).hasPrefix("1.200 more exceptions"))
        let text = ValueRowPolicy.coverageSummary(
            fresh: 1, total: 1500, delayed: 2, stale: 0, unavailable: 0, neverObserved: 0, locale: de)
        #expect(text == "1 of 1.500 reporting now, 2 delayed")
    }

    @Test func favouritesUsesOneLabel() {
        #expect(ValueRowPolicy.favouritesLabel == "Favourites")
    }
}
