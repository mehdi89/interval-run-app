package com.mehdi89.intervalrun

import kotlin.math.abs
import org.junit.Assert.*
import org.junit.Test

class EngineTest {
    @Test fun presetsHaveStableIdentityAndStructure() {
        assertEquals((1..6).map { "94B73CEE-ED69-44C5-BFF2-00000000000$it" }, builtIns.map { it.id })
        assertEquals(listOf(7, 15, 24, 9, 2, 9), builtIns.map { it.steps.size })
        assertEquals(listOf(1500, 480, 720, 240, 0, 780), builtIns.map { it.steps.sumOf(Step::seconds) })
        assertEquals(listOf(0, 0, 0, 5000, 0, 0), builtIns.map { it.steps.sumOf(Step::meters) })
        assertEquals(listOf(0, 7, 0, 0, 2, 0), builtIns.map { it.steps.count { s -> s.seconds + s.meters == 0 } })
        assertEquals("Fartlek", builtIns.single { it.open }.name)
        assertTrue(builtIns.all { it.valid })
    }

    @Test fun eachTimedPresetStopsAtItsLastBoundaryEvenAfterDeepSleep() {
        listOf(0, 2, 5).forEach { index ->
            val plan = builtIns[index]
            val engine = Engine(plan, 100, 300)
            engine.tick(4_000_300)
            val run = checkNotNull(engine.result())
            assertEquals(plan.steps, run.splits.map { it.step })
            assertTrue(run.splits.all { it.completed && it.seconds == it.step.seconds.toDouble() })
            assertNull(engine.live())
            engine.finish(5_000_300)
            assertEquals(run, engine.result())
        }
    }

    @Test fun hillsWaitForManualWalkBackAndFinishAfterLastEffort() {
        val engine = Engine(builtIns[1], 0, 0)
        repeat(8) { index ->
            val offset = index * 150_000L
            engine.tick(offset + 60_000)
            if (index < 7) {
                engine.tick(offset + 150_000)
                val live = checkNotNull(engine.live())
                assertEquals(Stage.WALK, live.step.stage)
                assertEquals(90.0, live.stepSeconds, 0.0)
                engine.next(offset + 150_000)
            }
        }
        val splits = checkNotNull(engine.result()).splits
        assertEquals(15, splits.size)
        assertTrue(splits.all { it.completed })
        assertEquals(Stage.HARD, splits.last().step.stage)
    }

    @Test fun kilometerIntervalsInterpolateRecoveryAndFinishWithoutTrailingWalk() {
        val engine = Engine(builtIns[3], 0, 0)
        engine.tick(3_000_000, Reading(6000.0, 500.0))
        val run = checkNotNull(engine.result())
        assertEquals(9, run.splits.size)
        assertEquals(5, run.splits.count { it.meters == 1000.0 && it.seconds == 500.0 && it.completed })
        assertEquals(4, run.splits.count { it.meters == 120.0 && it.seconds == 60.0 && it.completed })
        assertEquals(5480.0, run.samples.single().meters, 0.0)
    }

    @Test fun interpolationUsesOnlyTheLatestSamplePair() {
        val workout = Workout("id", "Mixed", listOf(Step(Stage.HARD, meters = 100), Step(Stage.EASY, 20)))
        val engine = Engine(workout, 0, 0)
        engine.tick(40_000, Reading(80.0, 500.0))
        engine.tick(50_000, Reading(40.0, 250.0))
        assertEquals(45.0, engine.live()!!.splits.single().seconds, 0.0)
        assertEquals(5.0, engine.live()!!.stepSeconds, 0.0)
        assertEquals(20.0, engine.live()!!.stepMeters, 0.0)
    }

    @Test fun manualIntervalsCycleAndTruncateOnFinish() {
        val engine = Engine(builtIns[4], 123, 10)
        engine.next(1010)
        engine.next(4010)
        assertEquals(0, engine.live()!!.index)
        engine.finish(8010)
        val run = checkNotNull(engine.result())
        assertEquals(123L, run.started)
        assertEquals(listOf(1.0, 3.0, 4.0), run.splits.map { it.seconds })
        assertTrue(run.splits.all { it.completed })
    }

    @Test fun pauseExcludesMovementAndSleepAndLeavesGapInTrace() {
        val engine = Engine(builtIns.first(), 123, 100)
        engine.tick(5100, Reading(12.0, 400.0))
        engine.togglePause(6100)
        engine.tick(10_000_000, Reading(100.0, 300.0))
        val paused = checkNotNull(engine.live())
        assertEquals(6.0, paused.elapsed, 0.0)
        assertEquals(12.0, paused.meters, 0.0)
        assertFalse(paused.tracking)
        assertNull(paused.pace)
        assertNull(paused.samples.last().pace)
        engine.togglePause(10_000_000)
        engine.tick(10_002_000, Reading(5.0, 400.0))
        assertEquals(8.0, engine.live()!!.elapsed, 0.0)
        assertEquals(17.0, engine.live()!!.meters, 0.0)
        engine.togglePause(10_003_000)
        engine.finish(20_000_000)
        assertEquals(9.0, engine.result()!!.splits.single().seconds, 0.0)
        assertFalse(engine.result()!!.splits.single().completed)
    }

    @Test fun tappingOnBoundaryDoesNotSkipTwoSteps() {
        val engine = Engine(builtIns[2], 0, 0)
        engine.next(30_001)
        assertEquals(1, engine.live()!!.index)
        assertTrue(engine.live()!!.splits.single().completed)
        engine.next(31_000)
        assertEquals(2, engine.live()!!.index)
        assertFalse(engine.live()!!.splits.last().completed)
    }

    @Test fun noLocationStillSupportsTimingAndManualDistanceExit() {
        val engine = Engine(builtIns[3], 0, 0)
        engine.tick(300_000)
        assertFalse(engine.live()!!.tracking)
        assertTrue(engine.live()!!.samples.isEmpty())
        engine.next(300_000)
        assertFalse(engine.live()!!.splits.single().completed)
        engine.tick(360_000)
        assertEquals(2, engine.live()!!.index)
        assertEquals(0.0, engine.live()!!.meters, 0.0)
    }

    @Test fun staleAndImpossibleMeasurementsDoNotPolluteResults() {
        val engine = Engine(builtIns[4], 0, 0)
        engine.tick(4000, Reading(10.0, 400.0))
        engine.tick(3000, Reading(1000.0, 50.0))
        engine.tick(5000, Reading(Double.NaN, 350.0))
        engine.tick(6000, Reading(-1.0, 500.0))
        engine.tick(20_000)
        val live = checkNotNull(engine.live())
        assertFalse(live.tracking)
        assertNull(live.pace)
        assertEquals(listOf(400.0, null), live.samples.map { it.pace })
        assertEquals(10.0, live.meters, 0.0)
        engine.tick(21_000, Reading(2.0, Double.POSITIVE_INFINITY))
        assertNull(engine.live()!!.pace)
    }

    @Test fun gapsJumpsPausesAndStationaryDriftNeverAddDistance() {
        val gps = DistanceFilter<Double> { a, b -> abs(a - b) }
        fun fix(meters: Double, time: Long, speed: Double? = 3.0) =
            gps.fix(meters, time, time, 5.0, speed)
        assertEquals(0.0, fix(0.0, 1000)!!.delta, 0.0)
        assertEquals(3.0, fix(3.0, 2000)!!.delta, 0.0)
        assertNull(fix(30.0, 2000))
        assertNull(fix(300.0, 3000))
        assertNull(gps.fix(5.0, 4000, 11_000, 5.0, 1.0))
        assertNull(gps.fix(5.0, 4000, 4000, 100.0, 1.0))
        assertEquals(0.0, fix(9.0, 4000, 0.0)!!.delta, 0.0)
        assertEquals(0.0, fix(1000.0, 20_000)!!.delta, 0.0)
        assertEquals(3.0, fix(1003.0, 21_000)!!.delta, 0.0)
        gps.reset()
        assertEquals(0.0, fix(1015.0, 22_000)!!.delta, 0.0)
    }

    @Test fun shortWalkingIncrementsAccumulateWithoutASpeedSensor() {
        val gps = DistanceFilter<Double> { a, b -> abs(a - b) }
        val readings = (0..6).map { gps.fix(it.toDouble(), it * 1000L, it * 1000L, 5.0, null)!! }
        assertEquals(6.0, readings.sumOf { it.delta }, 0.0)
        assertEquals(1000.0, readings.last().pace!!, 0.0)
    }

    @Test fun invalidPlansAndEmptyRunsAreRefused() {
        val workout = builtIns.first()
        assertFalse(workout.copy(steps = emptyList()).valid)
        assertFalse(workout.copy(steps = listOf(Step(Stage.HARD, 20, 40))).valid)
        assertFalse(workout.copy(steps = List(3000) { Step(Stage.HARD, meters = 1_000_000) }).valid)
        assertFalse(workout.copy(name = " ").valid)
        val engine = Engine(workout, 1, 2)
        engine.finish(2)
        assertNull(engine.result())
    }
}
