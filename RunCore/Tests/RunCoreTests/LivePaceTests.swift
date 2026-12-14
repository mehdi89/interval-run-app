import XCTest
@testable import RunCore

final class LivePaceTests: XCTestCase {
    func testDistanceOnlyUsesElapsedDistanceAndRejectsNoise() {
        var pace = LivePace()
        pace.record(elapsed: 1, meters: 0)
        pace.record(elapsed: 3, meters: 2)
        XCTAssertNil(pace.current)
        pace.record(elapsed: 5, meters: 15)
        XCTAssertEqual(pace.current, 1000 / 3.0)
        pace.record(elapsed: 10, meters: 25)
        XCTAssertEqual(pace.current, 400)
        pace.record(elapsed: 15, meters: 35)
        XCTAssertEqual(pace.current, 500)
        pace.record(elapsed: 18, meters: 35)
        XCTAssertEqual(pace.points.last?.elapsed, 15)
        pace.expire(at: 31)
        XCTAssertNil(pace.current)
        pace.record(elapsed: 32, meters: 100)
        XCTAssertNil(pace.current)
        pace.record(elapsed: 36, meters: 110)
        XCTAssertEqual(pace.current, 400)
    }

    func testEarlyDistanceAndStaleCallbacks() {
        var pace = LivePace()
        pace.record(elapsed: 21, meters: 10)
        XCTAssertEqual(pace.current, 2100)
        pace = LivePace(elapsed: 30, meters: 100)
        pace.record(elapsed: 31, meters: 120, secondsPerKm: 300, speedAge: 2, distanceAge: 2)
        pace.record(elapsed: 32, meters: .nan, secondsPerKm: .infinity)
        pace.record(elapsed: 33, meters: 100, secondsPerKm: 0)
        XCTAssertNil(pace.current)
        pace.record(elapsed: 34, meters: 110, secondsPerKm: 310, speedAge: 1)
        XCTAssertEqual(pace.current, 310)
        pace.record(elapsed: 42, meters: 110, secondsPerKm: 310, speedAge: 9)
        XCTAssertEqual(pace.points.last?.elapsed, 33)
        pace.expire(at: 49)
        XCTAssertNil(pace.current)
    }

    func testSustainedEasingOnlyOnActiveHardEffort() {
        var pace = LivePace()
        for t in 0...23 {
            pace.record(elapsed: Double(t), meters: 0, secondsPerKm: t < 12 ? 300 : 330)
        }
        XCTAssertTrue(pace.easing(stage: .hard, elapsed: 23, paused: false))
        for stage in [Stage.easy, .walk, .warmup, .cooldown] {
            XCTAssertFalse(pace.easing(stage: stage, elapsed: 23, paused: false))
        }
        XCTAssertFalse(pace.easing(stage: .hard, elapsed: 23, paused: true))
        XCTAssertFalse(pace.easing(stage: .hard, elapsed: 28, paused: false))
        pace.record(elapsed: 24, meters: 0, secondsPerKm: 300)
        XCTAssertFalse(pace.easing(stage: .hard, elapsed: 24, paused: false))
    }

    func testNoEncouragementForSparseOrTransientSlowing() {
        for variant in 0..<5 {
            var pace = LivePace()
            for t in 0...23 {
                if variant == 0 && (9...15).contains(t) { continue }
                let seconds: Double
                switch variant {
                case 0: seconds = t < 12 ? 300 : 355
                case 1: seconds = t == 23 ? 400 : 300
                case 2: seconds = t < 12 ? 310 : 300
                case 3: seconds = t < 12 ? 300 : 303
                default: seconds = 300
                }
                pace.record(elapsed: Double(t), meters: 0, secondsPerKm: seconds)
            }
            XCTAssertFalse(pace.easing(stage: .hard, elapsed: 23, paused: false))
        }
    }

    func testOneSlowDistanceSampleCannotEarnEncouragement() {
        for sustained in [false, true] {
            var pace = LivePace()
            var meters = 0.0
            for t in 1...39 {
                if sustained {
                    meters += t >= 28 ? 2.5 : 10.0 / 3
                } else {
                    meters += t == 30 ? 0.5 : 10.0 / 3
                }
                pace.record(elapsed: Double(t), meters: meters)
            }
            XCTAssertEqual(pace.easing(stage: .hard, elapsed: 39, paused: false), sustained)
        }
    }

    func testSparseDistanceBatchesRefreshPaceWithoutCoachingAcrossGaps() {
        for period in [9.0, 12, 16, 20] {
            var pace = LivePace()
            for index in 1...5 {
                let time = Double(index) * period
                if period > 15 && index > 1 {
                    pace.expire(at: time - period + 15.5)
                    XCTAssertNil(pace.current)
                }
                pace.expire(at: time)
                pace.record(elapsed: time, meters: time * 2.5)
                XCTAssertEqual(pace.current, 400)
                XCTAssertEqual(pace.points.last?.elapsed, time)
                XCTAssertFalse(pace.easing(stage: .hard, elapsed: time, paused: false))
            }
            pace.expire(at: 5 * period + 16)
            XCTAssertNil(pace.current)
        }
    }

    func testDistanceBurstsAndOutageDoNotShareAWindow() {
        var pace = LivePace()
        for t in [12.0, 13, 24, 25, 36, 37] {
            pace.record(elapsed: t, meters: t * 3)
            XCTAssertEqual(pace.points.last?.elapsed, t - t.truncatingRemainder(dividingBy: 12))
            XCTAssertEqual(pace.current, 1000 / 3.0)
        }
        pace = LivePace()
        for t in 1...20 {
            pace.record(elapsed: Double(t), meters: Double(t) * 3)
        }
        for t in 29...32 {
            pace.record(elapsed: Double(t), meters: 60 + Double(t - 28) * 3)
            XCTAssertEqual(pace.points.last?.elapsed, 20)
        }
        pace.record(elapsed: 33, meters: 75)
        XCTAssertEqual(pace.points.last?.elapsed, 33)
        XCTAssertEqual(pace.current, 1000 / 3.0)
        XCTAssertEqual(pace.points.count, 1)
    }

    func testEarlyOutageDoesNotEstablishBatchCadence() {
        var pace = LivePace()
        for t in [1.0, 2, 3] {
            pace.record(elapsed: t, meters: t * 3)
        }
        pace.record(elapsed: 12, meters: 12)
        XCTAssertNil(pace.current)
        pace.record(elapsed: 16, meters: 24)
        XCTAssertEqual(pace.current, 1000 / 3.0)
        pace.expire(at: 37)
        pace.record(elapsed: 37, meters: 27)
        pace.record(elapsed: 46, meters: 30)
        XCTAssertNil(pace.current)
    }

    func testRepeatedOutagesNeedCorroboratingDistance() {
        for acrossGap in [3.0, 27.0] {
            var pace = LivePace()
            for start in [1.0, 12.0, 23.0] {
                let prior = ((start - 1) / 11) * (6 + acrossGap)
                for offset in [0.0, 1, 2] {
                    pace.record(elapsed: start + offset, meters: prior + 3 * (offset + 1))
                }
            }
            if acrossGap == 3 {
                XCTAssertNil(pace.current)
            } else {
                XCTAssertEqual(pace.current, 1000 / 3.0)
            }
        }
    }

    func testFiveSecondPairsHaveEnoughMovementForPace() {
        var pace = LivePace()
        for t in [9.0, 23, 37] {
            pace.record(elapsed: t, meters: t * 3)
            pace.record(elapsed: t + 5, meters: (t + 5) * 3)
            XCTAssertEqual(pace.current, 1000 / 3.0)
            XCTAssertEqual(pace.points.last?.elapsed, t + 5)
        }
    }

    func testWindowBoundedByTimeAndSampleRate() {
        var pace = LivePace()
        for tick in 0...1800 {
            pace.record(elapsed: Double(tick) / 10, meters: Double(tick) / 3, secondsPerKm: 300)
        }
        XCTAssertLessThanOrEqual(pace.points.count, 61)
        XCTAssertLessThanOrEqual(pace.span, 60)
        XCTAssertGreaterThan(pace.span, 59)
        pace.record(elapsed: 190, meters: 600, secondsPerKm: 290)
        XCTAssertEqual(pace.points.count, 1)
    }
}
