import XCTest
@testable import Fiddle

@MainActor
final class PageLifecycleTests: XCTestCase {
    private var loads = 0
    private var unloads = 0
    private var isBusy = false
    /// Timers the lifecycle asked for, fired by hand so no test has to wait.
    private var timers: [(delay: TimeInterval, work: DispatchWorkItem)] = []

    private func makeLifecycle() -> PageLifecycle {
        PageLifecycle(
            isBusy: { [unowned self] in isBusy },
            load: { [unowned self] in loads += 1 },
            unload: { [unowned self] in unloads += 1 },
            schedule: { [unowned self] delay, work in timers.append((delay, work)) }
        )
    }

    func testNothingLoadsUntilTheSurfaceIsShown() {
        let page = makeLifecycle()
        XCTAssertFalse(page.isLoaded)
        page.surfaceHidden()
        XCTAssertEqual(loads, 0)
        XCTAssertTrue(timers.isEmpty, "a page that never loaded has nothing to unload")
        page.surfaceShown()
        XCTAssertTrue(page.isLoaded)
        XCTAssertEqual(loads, 1)
    }

    func testShowingALoadedSurfaceDoesNotLoadItAgain() {
        let page = makeLifecycle()
        page.surfaceShown()
        page.surfaceShown()
        XCTAssertEqual(loads, 1)
    }

    func testUnloadsThirtySecondsAfterHidingAndLoadsAgainOnReopen() {
        let page = makeLifecycle()
        page.surfaceShown()
        page.surfaceHidden()
        XCTAssertEqual(timers.map(\.delay), [30])
        XCTAssertEqual(unloads, 0, "still inside the grace period")
        timers[0].work.perform()
        XCTAssertEqual(unloads, 1)
        XCTAssertFalse(page.isLoaded)
        page.surfaceShown()
        XCTAssertEqual(loads, 2)
    }

    func testReopeningDuringTheGracePeriodKeepsThePage() {
        let page = makeLifecycle()
        page.surfaceShown()
        page.surfaceHidden()
        page.surfaceShown()
        XCTAssertTrue(timers[0].work.isCancelled)
        timers[0].work.perform()   // a cancelled item does nothing
        XCTAssertEqual(unloads, 0)
        XCTAssertEqual(loads, 1)
        page.surfaceHidden()
        XCTAssertEqual(timers.count, 2, "hiding again starts a fresh grace period")
    }

    func testRepeatedHiddenSignalsStartOneTimer() {
        let page = makeLifecycle()
        page.surfaceShown()
        page.surfaceHidden()
        page.surfaceHidden()
        XCTAssertEqual(timers.count, 1)
    }

    func testABusyPageStaysLoadedAndIsCheckedAgainLater() {
        let page = makeLifecycle()
        page.surfaceShown()
        page.surfaceHidden()
        isBusy = true
        timers[0].work.perform()
        XCTAssertEqual(unloads, 0)
        XCTAssertTrue(page.isLoaded)
        XCTAssertEqual(timers.count, 2)
        isBusy = false
        timers[1].work.perform()
        XCTAssertEqual(unloads, 1)
    }

    func testADiscardedPageLoadsAgainOnTheNextShow() {
        let page = makeLifecycle()
        page.surfaceShown()
        XCTAssertTrue(page.isShown)
        page.discard()
        XCTAssertEqual(unloads, 1)
        XCTAssertFalse(page.isLoaded)
        XCTAssertFalse(page.isShown)
        page.surfaceShown()
        XCTAssertEqual(loads, 2)
    }

    func testDiscardingAHiddenPageLeavesNoTimerForTheNextOne() {
        let page = makeLifecycle()
        page.surfaceShown()
        page.surfaceHidden()
        XCTAssertFalse(page.isShown)
        page.discard()
        page.surfaceShown()
        timers[0].work.perform()
        XCTAssertEqual(unloads, 1, "the old page's timer must not take the new page away")
        XCTAssertTrue(page.isLoaded)
    }
}
