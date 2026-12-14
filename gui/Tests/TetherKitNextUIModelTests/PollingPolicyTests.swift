import XCTest

@testable import TetherKitNextUIModel

/// Poll pacing. Polling at the foreground pace with only the menu bar item visible cost ~17% CPU.
final class PollingPolicyTests: XCTestCase {
    private func context(window: Bool = false, panel: Bool = false, session: Bool = false,
                         speed: Bool = true) -> PollingPolicy.Context {
        .init(windowVisible: window, menuPanelVisible: panel, sessionActive: session, menuBarShowsSpeed: speed)
    }

    func testForegroundPollsAtFullPace() {
        XCTAssertEqual(PollingPolicy.interval(context(window: true)), .milliseconds(500))
        XCTAssertEqual(PollingPolicy.interval(context(panel: true, session: true)), .milliseconds(500))
    }

    func testMenuBarOnlyWithLiveRatesPollsOncePerSecond() {
        XCTAssertEqual(PollingPolicy.interval(context(session: true)), .seconds(1))
    }

    func testMenuBarOnlyWithoutRatesOrSessionPollsEveryTwoSeconds() {
        XCTAssertEqual(PollingPolicy.interval(context(session: true, speed: false)), .seconds(2))
        XCTAssertEqual(PollingPolicy.interval(context()), .seconds(2))
    }

    func testForegroundRunsEveryPartOnEveryPoll() {
        for work in PollingPolicy.Work.allCases {
            XCTAssertTrue(PollingPolicy.isDue(work, lastRun: 100, now: 100.5, context(window: true)))
        }
    }

    func testBackgroundSpacesOutTheSecondaryParts() {
        let background = context(session: true)
        XCTAssertFalse(PollingPolicy.isDue(.helperVersion, lastRun: 100, now: 105, background))
        XCTAssertTrue(PollingPolicy.isDue(.helperVersion, lastRun: 100, now: 110, background))
        XCTAssertFalse(PollingPolicy.isDue(.feed, lastRun: 100, now: 104, background))
        XCTAssertTrue(PollingPolicy.isDue(.feed, lastRun: 100, now: 105, background))
        XCTAssertTrue(PollingPolicy.isDue(.network, lastRun: 100, now: 105, background))
    }

    func testNeverRunWorkIsAlwaysDue() {
        for work in PollingPolicy.Work.allCases {
            XCTAssertTrue(PollingPolicy.isDue(work, lastRun: nil, now: 0, context()))
        }
    }
}
