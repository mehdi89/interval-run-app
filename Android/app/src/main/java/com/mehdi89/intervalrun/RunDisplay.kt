package com.mehdi89.intervalrun

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

internal val Stage.title: String get() = when (this) {
    Stage.HARD -> "Hard run"
    Stage.EASY -> "Easy jog"
    Stage.WALK -> "Walk"
    Stage.WARMUP -> "Warm-up"
    Stage.COOLDOWN -> "Cooldown"
}

internal val Stage.shortName: String get() = when (this) {
    Stage.HARD -> "Hard"
    Stage.EASY -> "Easy"
    else -> title
}

// Round only when rendering. Live, confirmation and saved totals must agree.
internal fun elapsedClock(seconds: Double) = clock(seconds.roundToInt())

internal fun clock(seconds: Int): String {
    val minutes = (seconds / 60) % 60
    val remainder = (seconds % 60).toString().padStart(2, '0')
    return if (seconds < 3600) "$minutes:$remainder"
    else "${seconds / 3600}:${minutes.toString().padStart(2, '0')}:$remainder"
}

internal fun runDate(millis: Long, pattern: String = "MMM d, yyyy · h:mm a"): String =
    Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern(pattern))

internal data class Units(val miles: Boolean) {
    val name = if (miles) "mi" else "km"
    val metersPerUnit = if (miles) 1609.344 else 1000.0
    val paceScale = metersPerUnit / 1000

    fun distanceNumber(meters: Double) = String.format(Locale.getDefault(), "%.2f", meters / metersPerUnit)

    fun distance(meters: Double, showZero: Boolean = false): String = when {
        !showZero && meters <= 0 -> "—"
        meters > 0 && meters / metersPerUnit < 0.005 -> "<0.01 $name"
        else -> "${distanceNumber(meters)} $name"
    }

    fun target(meters: Int): String {
        if (!miles && meters < 1000) return "$meters m"
        val value = meters / metersPerUnit
        if (miles && value < 0.005) return "<0.01 mi"
        val precise = String.format(Locale.ROOT, if (miles) "%.2f" else "%.3f", value)
        return "${precise.trimEnd('0').trimEnd('.')} $name"
    }

    fun trigger(step: Step) = when {
        step.seconds > 0 -> clock(step.seconds)
        step.meters > 0 -> target(step.meters)
        else -> "Manual"
    }

    fun repeatTarget(step: Step) =
        trigger(step) + step.targetPace?.let { " at ${pace(it.toDouble())}/$name" }.orEmpty()

    fun pace(perKm: Double?) = perKm?.let { clock((it * paceScale).roundToInt()) } ?: "—"

    fun change(from: Double, to: Double): String {
        val delta = (from * paceScale).roundToInt() - (to * paceScale).roundToInt()
        return if (delta == 0) "Same pace"
        else "${abs(delta)} sec/$name ${if (delta > 0) "faster" else "slower"}"
    }

    fun summary(workout: Workout): String {
        if (workout.open) return "Open · ${workout.steps.size} intervals per cycle"
        val hard = workout.steps.count { it.stage == Stage.HARD }
        val seconds = workout.steps.sumOf { it.seconds }
        val meters = workout.steps.sumOf { it.meters.toLong() }
        val pieces = buildList {
            if (meters > 0) add(if (meters <= Int.MAX_VALUE) target(meters.toInt()) else distance(meters.toDouble()))
            if (seconds > 0) add(if (seconds % 60 == 0) "${seconds / 60} min" else clock(seconds))
            if (workout.steps.any { it.manual }) add("manual")
        }
        val count = if (hard > 1) "$hard rounds" else "${workout.steps.size} interval${if (workout.steps.size == 1) "" else "s"}"
        return "$count · ${pieces.joinToString(" + ")}"
    }
}

internal val Step.manual get() = seconds == 0 && meters == 0
internal val Run.totalMeters get() = splits.sumOf { it.meters }
internal val Run.activeSeconds get() = splits.sumOf { it.seconds }

internal fun measuredPace(seconds: Double, meters: Double): Double? {
    if (meters <= 0 || seconds <= 0) return null
    return (seconds * 1000 / meters).takeIf { it.isFinite() && it > 0 }
}

internal val Split.measuredPace get() = measuredPace(seconds, meters)

// Every completed interval must contribute both time and distance. Dropping
// just the unmeasured efforts would turn a partial record into a comparison.
internal fun weightedPace(splits: List<Split>): Double? {
    val complete = splits.filter { it.completed }
    if (complete.any { it.measuredPace == null }) return null
    return measuredPace(complete.sumOf { it.seconds }, complete.sumOf { it.meters })
}

internal fun Double?.plausiblePace() = this?.takeIf { it in (1000.0 / 12)..3600.0 }

internal fun previousPace(step: Step, splits: List<Split>): Double? {
    if (step.manual) return null
    return splits.lastOrNull { it.completed && it.step == step }?.measuredPace.plausiblePace()
}

internal data class EffortComparison(val step: Step, val first: Double, val last: Double)

internal data class HardFinish(val first: Double, val last: Double, val commonTarget: Step?)

/** The headline always uses the endpoints, even if another target has better coverage. */
internal fun hardFinish(splits: List<Split>): HardFinish? {
    val firstIndex = splits.indexOfFirst { it.completed && it.step.stage == Stage.HARD }
    val lastIndex = splits.indexOfLast { it.completed && it.step.stage == Stage.HARD }
    if (firstIndex == lastIndex) return null
    val first = splits[firstIndex]
    val last = splits[lastIndex]
    val opening = first.measuredPace ?: return null
    val closing = last.measuredPace ?: return null
    return HardFinish(opening, closing, first.step.takeIf { it == last.step && !it.manual })
}

/** Most recent matching pair first. A missing endpoint must not promote an intermediate reading. */
internal fun matchingEfforts(splits: List<Split>): List<EffortComparison> =
    splits.asReversed().filter { it.completed && it.step.stage == Stage.HARD && !it.step.manual }
        .groupBy { it.step }.mapNotNull { (step, repeats) ->
            if (repeats.size < 2) return@mapNotNull null
            val first = repeats.last().measuredPace ?: return@mapNotNull null
            val last = repeats.first().measuredPace ?: return@mapNotNull null
            EffortComparison(step, first, last)
        }

internal val Run.finishedAsPlanned: Boolean get() = splits.isNotEmpty() &&
    (workout.open || splits.size == workout.steps.size) &&
    splits.withIndex().all { (i, split) -> split.completed && split.step == workout.steps[i % workout.steps.size] }

internal data class PacePoint(val run: Run, val pace: Double)

internal fun progress(workout: Workout, history: List<Run>): List<PacePoint> {
    val hardOnly = workout.steps.any { it.stage == Stage.HARD }
    return history.mapNotNull { run ->
        if (run.workout.id != workout.id || run.workout.steps != workout.steps ||
            run.workout.open != workout.open || !run.finishedAsPlanned) return@mapNotNull null
        val efforts = if (hardOnly) run.splits.filter { it.step.stage == Stage.HARD } else run.splits
        weightedPace(efforts)?.let { PacePoint(run, it) }
    }.sortedBy { it.run.started }
}

internal fun progressSummary(data: List<PacePoint>, units: Units) = when (data.size) {
    0 -> null
    1 -> "Baseline · ${units.pace(data.first().pace)}/${units.name}"
    else -> "${units.change(data.first().pace, data.last().pace)} · ${data.size} runs"
}

internal enum class Period(val title: String, val count: Int, val label: String) {
    DAYS("7 days", 7, "EEEEE"), WEEKS("4 weeks", 4, "MMM d"), MONTHS("12 months", 12, "MMMMM");

    fun starts(today: LocalDate) = List(count) {
        val remaining = (count - it - 1).toLong()
        when (this) {
            DAYS -> today.minusDays(remaining)
            WEEKS -> today.minusDays(remaining * 7 + 6)
            MONTHS -> today.withDayOfMonth(1).minusMonths(remaining)
        }
    }
}

internal data class Bucket(val start: LocalDate, val meters: Double, val count: Int)

internal data class EffortSummary(val pace: Double?, val measured: Int, val completed: Int)

internal val effortStages = listOf(Stage.HARD, Stage.EASY, Stage.WALK)

private fun List<Run>.efforts(stage: Stage): EffortSummary {
    var completed = 0
    var measured = 0
    var seconds = 0.0
    var meters = 0.0
    for (run in this) for (split in run.splits) {
        if (!split.completed || split.step.stage != stage) continue
        completed++
        if (split.measuredPace == null) continue
        measured++
        seconds += split.seconds
        meters += split.meters
    }
    return EffortSummary(measuredPace(seconds, meters), measured, completed)
}

internal data class Overview(
    val buckets: List<Bucket>, val count: Int, val seconds: Double, val meters: Double,
    val pace: Double?, val unmeasured: Int, val efforts: Map<Stage, EffortSummary>
)

internal fun overview(
    history: List<Run>, period: Period, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()
): Overview {
    val starts = period.starts(now.atZone(zone).toLocalDate())
    val first = starts.first().atStartOfDay(zone).toInstant().toEpochMilli()
    val runs = history.filter { it.started in first..now.toEpochMilli() && it.activeSeconds > 0 }
    val groups = runs.groupBy { run ->
        val date = Instant.ofEpochMilli(run.started).atZone(zone).toLocalDate()
        starts.last { it <= date }
    }
    val buckets = starts.map {
        val entries = groups[it].orEmpty()
        Bucket(it, entries.sumOf { run -> run.totalMeters }, entries.size)
    }
    val meters = buckets.sumOf { it.meters }
    val measured = runs.filter { it.totalMeters > 0 }
    val pace = measuredPace(measured.sumOf { it.activeSeconds }, meters)
    return Overview(buckets, runs.size, runs.sumOf { it.activeSeconds }, meters, pace, runs.size - measured.size,
        effortStages.associateWith { runs.efforts(it) }.filterValues { it.completed > 0 })
}

internal data class DistanceGoal(val target: Int, val longest: Double) {
    val reached get() = longest >= target
    val fraction get() = (longest / target).toFloat().coerceIn(0f, 1f)
}

internal fun distanceGoal(meters: Int, runs: List<Run>) = if (meters > 0)
    DistanceGoal(meters, runs.maxOfOrNull { it.totalMeters } ?: 0.0) else null
