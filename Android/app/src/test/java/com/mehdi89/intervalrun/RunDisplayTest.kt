package com.mehdi89.intervalrun

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Test

class RunDisplayTest {
    private val km = Units(false)
    private val mi = Units(true)
    private val hard = Step(Stage.HARD, seconds = 60)
    private val easy = Step(Stage.EASY, seconds = 30)
    private val workout = Workout("repeat", "Repeat", listOf(hard, easy, hard))
    private val splits = listOf(
        Split(hard, 60.0, 300.0, true),
        Split(easy, 30.0, 50.0, true),
        Split(hard, 60.0, 100.0, true)
    )
    private val run = Run("a", workout, 1_000L, splits)

    @Test fun historyWeightsMeasuredEffortsAcrossRunsAndKeepsRecoverySeparate() {
        val later = run.copy(id = "b", started = 2_000L, splits = listOf(
            Split(hard.copy(seconds = 120), 120.0, 200.0, true),
            Split(easy, 30.0, 0.0, true), Split(hard, 20.0, 100.0, false),
            Split(Step(Stage.WALK, 60), 60.0, 50.0, true)
        ))
        val data = overview(listOf(run, later, run.copy(started = 4_000L)), Period.DAYS, Instant.ofEpochMilli(3000), ZoneId.of("UTC"))
        assertEquals(EffortSummary(400.0, 3, 3), data.efforts[Stage.HARD])
        assertEquals(EffortSummary(600.0, 1, 2), data.efforts[Stage.EASY])
        assertEquals(EffortSummary(1200.0, 1, 1), data.efforts[Stage.WALK])
        assertEquals("10:44", mi.pace(data.efforts.getValue(Stage.HARD).pace))
        val timer = overview(listOf(later.copy(splits = later.splits.drop(1))), Period.DAYS, Instant.ofEpochMilli(3000))
        assertEquals(EffortSummary(null, 0, 1), timer.efforts[Stage.EASY])
        assertNull(timer.efforts[Stage.HARD])
    }

    @Test fun historyIncludesWalksWithoutCountingPartialOrUnmeasuredPace() {
        val strong = builtIns[3]
        val intervals = strong.steps.map { step ->
            if (step.stage == Stage.HARD) Split(step, 300.0, 1000.0, true)
            else Split(step, 60.0, 80.0, true)
        }
        fun efforts(splits: List<Split>) = overview(listOf(run.copy(workout = strong, splits = splits)),
            Period.DAYS, Instant.ofEpochMilli(2000), ZoneId.of("UTC")).efforts
        val complete = efforts(intervals)
        assertEquals(listOf(Stage.HARD, Stage.WALK), complete.keys.toList())
        assertEquals(EffortSummary(300.0, 5, 5), complete[Stage.HARD])
        assertEquals(EffortSummary(750.0, 4, 4), complete[Stage.WALK])
        assertEquals("20:07", mi.pace(complete.getValue(Stage.WALK).pace))

        val walk = intervals[1]
        val missing = walk.copy(meters = 0.0)
        val partial = walk.copy(seconds = 10.0, completed = false)
        assertEquals(mapOf(Stage.WALK to EffortSummary(750.0, 1, 2)), efforts(listOf(walk, missing, partial)))
        assertEquals(mapOf(Stage.WALK to EffortSummary(null, 0, 1)), efforts(listOf(missing)))
        assertTrue(efforts(listOf(partial)).isEmpty())
    }

    @Test fun completedEffortsKeepMeasurementsOutsideLivePaceRange() {
        val slow = listOf(Split(hard, 60.0, 15.0, true), splits[1], Split(hard, 60.0, 25.0, true))
        val summary = overview(listOf(run.copy(splits = slow)), Period.DAYS, Instant.ofEpochMilli(2000), ZoneId.of("UTC"))
        assertEquals(EffortSummary(3000.0, 2, 2), summary.efforts[Stage.HARD])
        assertEquals(HardFinish(4000.0, 2400.0, hard), hardFinish(slow))
        assertEquals(EffortComparison(hard, 4000.0, 2400.0), matchingEfforts(slow).single())
        assertNull(previousPace(hard, slow.take(1)))
    }

    @Test fun distinguishOverallChangeFromMatchedRepeats() {
        val first = Split(hard, 60.0, 200.0, true)
        val last = Split(hard.copy(seconds = 120), 120.0, 120000.0 / 270.0, true)
        val mixed = listOf(first, splits[1], last)
        val (opening, closing) = requireNotNull(hardFinish(mixed))
        assertEquals("30 sec/km faster", km.change(opening, closing))
        assertTrue(matchingEfforts(mixed).isEmpty())
        val both = listOf(first, splits.last(), last)
        assertEquals(1, matchingEfforts(both).size)
        assertEquals(hardFinish(mixed), hardFinish(both))
        assertNull(requireNotNull(hardFinish(mixed)).commonTarget)
        assertEquals(hard, requireNotNull(hardFinish(splits)).commonTarget)
        assertNull(hardFinish(listOf(first, last.copy(meters = 0.0))))
        assertNull(hardFinish(listOf(first, last.copy(completed = false))))
        assertNotNull(hardFinish(mixed.map { it.copy(step = Step(Stage.HARD)) }))
    }

    @Test fun missingFirstOrLastPyramidSplitNeverPromotesTheMiddlePair() {
        val pyramid = builtIns[5].steps.map { Split(it, it.seconds.toDouble(), it.seconds * 3.0, true) }
        for (missing in listOf(0, pyramid.lastIndex)) {
            val withGap = pyramid.mapIndexed { i, s -> if (i == missing) s.copy(meters = 0.0) else s }
            assertNull(hardFinish(withGap))
            assertEquals(120, matchingEfforts(withGap).single().step.seconds)
        }
        assertNull(hardFinish(emptyList()))
    }

    @Test fun comparisonsMatchTargetDurationDistanceAndPaceWithoutReplacingMissingEndpoints() {
        assertEquals("1:00", km.repeatTarget(hard))
        assertEquals("1:00 at 4:30/km", km.repeatTarget(hard.copy(targetPace = 270)))
        assertEquals("1:00 at 7:15/mi", mi.repeatTarget(hard.copy(targetPace = 270)))
        val a = splits.first()
        val b = splits.last()
        val kmStep = hard.copy(seconds = 0, meters = 1000)
        val pair = listOf(a, a.copy(step = kmStep, seconds = 300.0, meters = 1000.0), splits[1], b,
            b.copy(step = kmStep, seconds = 310.0, meters = 1000.0))
        val comparisons = matchingEfforts(pair)
        assertEquals(listOf(kmStep, hard), comparisons.map { it.step })
        assertEquals("10 sec/km slower", km.change(comparisons.first().first, comparisons.first().last))
        assertTrue(matchingEfforts(listOf(a, b.copy(step = hard.copy(targetPace = 300)))).isEmpty())
        assertTrue(matchingEfforts(listOf(a, b, b.copy(meters = 0.0))).isEmpty())
        assertTrue(matchingEfforts(listOf(a, b.copy(completed = false))).isEmpty())
        assertTrue(matchingEfforts(listOf(a, b).map { it.copy(step = Step(Stage.HARD)) }).isEmpty())
        assertTrue(matchingEfforts(listOf(a, b).map { it.copy(step = easy) }).isEmpty())
    }

    @Test fun completedPaceUsesSummedTimeOverSummedMeters() {
        val efforts = splits.filter { it.step.stage == Stage.HARD }
        assertEquals(300.0, weightedPace(efforts)!!, 0.001)
        assertEquals(600.0, weightedPace(listOf(splits[1]))!!, 0.001)
        assertEquals(300.0, weightedPace(efforts + Split(hard, 20.0, 2.0, false))!!, 0.001)
        assertNull(weightedPace(efforts + Split(hard, 60.0, 0.0, true)))
        assertNull(weightedPace(listOf(Split(hard, 20.0, 2.0, false))))
        assertNull(measuredPace(Double.NaN, 200.0))
        assertNull(measuredPace(15.0, 0.0))
    }

    @Test fun paceProgressRejectsDifferentPlansSkipsAndIncompleteEfforts() {
        val faster = run.copy(id = "b", started = 2000L, splits = splits.map { it.copy(meters = it.meters * 1.2) })
        val altered = listOf(
            run.copy(workout = workout.copy(id = "other")),
            run.copy(workout = workout.copy(open = true)),
            run.copy(workout = workout.copy(steps = listOf(hard.copy(targetPace = 260), easy, hard))),
            run.copy(splits = splits.dropLast(1)),
            run.copy(splits = splits.map { it.copy(completed = false) }),
            run.copy(splits = splits.map { it.copy(meters = 0.0) })
        )
        val result = progress(workout, altered + faster + run)
        assertEquals(listOf(run, faster), result.map { it.run })
        assertEquals("50 sec/km faster · 2 runs", progressSummary(result, km))
        assertEquals("81 sec/mi faster · 2 runs", progressSummary(result, mi))
        assertEquals("Baseline · 5:00/km", progressSummary(result.take(1), km))
        assertNull(progressSummary(emptyList(), km))
        assertEquals("50 sec/km slower", km.change(250.0, 300.0))
        assertEquals("Same pace", km.change(300.15, 300.3))
    }

    @Test fun workoutsWithoutHardIntervalsUseOverallPace() {
        val walking = Workout("walk", "Walk", listOf(easy))
        val record = run.copy(workout = walking, splits = listOf(splits[1]))
        assertEquals(600.0, progress(walking, listOf(record)).single().pace, 0.001)
        assertTrue(record.finishedAsPlanned)
    }

    @Test fun previousPaceUsesOnlyMatchingMeasuredCompletedRepeats() {
        assertEquals(600.0, previousPace(hard, splits)!!, 0.001)
        assertEquals(200.0, previousPace(hard, splits.dropLast(1) + splits.last().copy(completed = false))!!, 0.001)
        assertNull(previousPace(hard.copy(seconds = 120), splits))
        assertNull(previousPace(hard.copy(targetPace = 265), splits))
        assertNull(previousPace(hard, splits + Split(hard, 60.0, 1.0, true)))
        assertNull(previousPace(Step(Stage.HARD), listOf(Split(Step(Stage.HARD), 60.0, 200.0, true))))
    }

    @Test fun calendarWindowsIncludeFirstLocalMidnightAndExcludeFutureRuns() {
        val zone = ZoneId.of("America/New_York")
        val today = LocalDate.parse("2026-03-10")
        val first = today.minusDays(6).atStartOfDay(zone).toInstant().toEpochMilli()
        val now = Instant.parse("2026-03-10T18:00:00Z")
        val data = overview(listOf(
            run.copy(started = first - 1),
            run.copy(started = first),
            run.copy(started = now.toEpochMilli(), splits = listOf(Split(easy, 100.0, 0.0, true))),
            run.copy(started = now.toEpochMilli() + 1)
        ), Period.DAYS, now, zone)
        assertEquals(2, data.count)
        assertEquals(1, data.unmeasured)
        assertEquals(450.0, data.meters, 0.001)
        assertEquals(250.0, data.seconds, 0.001)
        assertEquals(150.0 * 1000 / 450, data.pace!!, 0.001)
        assertEquals(1, data.buckets.first().count)
        assertEquals(1, data.buckets.last().count)
        assertEquals(today.minusDays(27), Period.WEEKS.starts(today).first())
        assertEquals(today.minusDays(6), Period.WEEKS.starts(today).last())
        assertEquals(LocalDate.parse("2025-04-01"), Period.MONTHS.starts(today).first())
        assertEquals(LocalDate.parse("2026-03-01"), Period.MONTHS.starts(today).last())
        assertNull(overview(emptyList(), Period.MONTHS, now, zone).pace)
    }

    @Test fun goalUsesLongestSingleRunIndependentlyOfTheViewingWindow() {
        val longer = run.copy(splits = splits.map { it.copy(meters = it.meters * 2) })
        val goal = distanceGoal(1000, listOf(run, longer))!!
        assertEquals(900.0, goal.longest, 0.001)
        assertEquals(0.9f, goal.fraction, 0.001f)
        assertFalse(goal.reached)
        assertTrue(distanceGoal(900, listOf(longer))!!.reached)
        assertEquals(1f, distanceGoal(400, listOf(longer))!!.fraction, 0f)
        assertEquals(0f, distanceGoal(1000, emptyList())!!.fraction, 0f)
        assertNull(distanceGoal(0, listOf(longer)))
    }

    @Test fun timeDistanceAndPaceRespectStoredMetricValues() {
        assertEquals("0:05", clock(5))
        assertEquals("0:51", elapsedClock(51.49))
        assertEquals("0:52", elapsedClock(51.71))
        assertEquals("1:00", elapsedClock(59.5))
        assertEquals("1:01:01", clock(3661))
        assertEquals("400 m", km.target(400))
        assertEquals("1 km", km.target(1000))
        assertEquals("1.25 km", km.target(1250))
        assertEquals("1 mi", mi.target(1609))
        assertEquals("8:03", mi.pace(300.0))
        assertEquals("—", km.pace(null))
        assertEquals("—", km.distance(0.0))
        assertEquals("Manual", mi.trigger(Step(Stage.WALK)))
        for (meters in listOf(1, 100, 200, 400, 800, 1000, 2000, 3000, 5000, 10_000, 1_000_000)) {
            for (unit in listOf(km, mi)) assertEquals(meters, parseDistance(distanceInput(meters, unit), unit))
        }
        assertEquals(1500, parseDistance("1,5", km))
        assertEquals(0, parseDistance("NaN", mi))
        assertEquals(0, parseDistance("-2", km))
    }

    @Test fun editingRepeatsNeverInventsFinalRecovery() {
        builtIns.forEach { workout ->
            val block = repeatingBlock(workout.steps)
            val expanded = List(workout.steps.size) { block[it % block.size] }
            assertEquals(workout.steps, expanded)
        }
        assertEquals(listOf(hard, easy), repeatingBlock(listOf(hard, easy, hard, easy)))
        assertEquals(workout.steps, repeatingBlock(workout.steps))
        assertEquals("4 rounds · 25 min", km.summary(builtIns[0]))
        assertEquals("5 rounds · 5 km + 4 min", km.summary(builtIns[3]))
    }
}
