package com.mehdi89.intervalrun

import java.util.Locale
import kotlinx.serialization.Serializable

@Serializable
enum class Stage { HARD, EASY, WALK, WARMUP, COOLDOWN }

/** Zero seconds and zero meters indicate a manual transition. Pace is seconds per km. */
@Serializable
data class Step(
    val stage: Stage,
    val seconds: Int = 0,
    val meters: Int = 0,
    val targetPace: Int? = null,
) {
    internal val valid: Boolean
        get() = seconds in 0..86_400 && meters in 0..1_000_000 &&
            (seconds == 0 || meters == 0) && (targetPace == null || targetPace in 1..36_000)
}

@Serializable
data class Workout(
    val id: String,
    val name: String,
    val steps: List<Step>,
    val open: Boolean = false,
) {
    internal val valid: Boolean
        get() = id.isNotBlank() && id.length <= 64 && name.isNotBlank() && name.length <= 200 &&
            name.none { it.isISOControl() || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069' } &&
            steps.size in 1..MAX_STEPS && steps.all { it.valid } &&
            steps.sumOf { it.meters.toLong() } <= Int.MAX_VALUE
}

@Serializable
data class Split(val step: Step, val seconds: Double, val meters: Double, val completed: Boolean)

/** A null pace breaks the trace when the sensor is unavailable or the run is paused. */
@Serializable
data class Sample(val seconds: Double, val meters: Double, val pace: Double?)

@Serializable
data class Run(
    val id: String,
    val workout: Workout,
    val started: Long,
    val splits: List<Split>,
    val samples: List<Sample> = emptyList(),
)

data class Live(
    val workout: Workout,
    val index: Int,
    val step: Step,
    val elapsed: Double,
    val meters: Double,
    val stepSeconds: Double,
    val stepMeters: Double,
    val splits: List<Split>,
    val samples: List<Sample>,
    val pace: Double?,
    val paused: Boolean,
    val tracking: Boolean,
    val gpsEnabled: Boolean,
)

data class RunState(
    val presets: List<Workout> = builtIns,
    val custom: List<Workout> = emptyList(),
    val runs: List<Run> = emptyList(),
    val live: Live? = null,
    val miles: Boolean = false,
    val sound: Boolean = true,
    val goalMeters: Int = 0,
    val selected: Run? = null,
    val notice: String? = null,
)

internal const val MAX_STEPS = 10_000

// Stable IDs match the built-in workouts on iPhone and Apple Watch.
internal val builtIns = listOf(
    preset(1, "Norwegian 4×4", 4, Step(Stage.HARD, 240), Step(Stage.EASY, 180)),
    preset(2, "Hill Repeats", 8, Step(Stage.HARD, 60), Step(Stage.WALK)),
    preset(3, "The 30/30", 12, Step(Stage.HARD, 30), Step(Stage.EASY, 30), finalRecovery = true),
    preset(4, "Strong Kilometers", 5, Step(Stage.HARD, meters = 1000), Step(Stage.WALK, 60)),
    preset(5, "Fartlek", 1, Step(Stage.HARD), Step(Stage.EASY), finalRecovery = true, open = true),
    Workout(
        presetId(6), "The Pyramid",
        listOf(60, 30, 120, 60, 180, 90, 120, 60, 60).mapIndexed { index, seconds ->
            Step(if (index % 2 == 0) Stage.HARD else Stage.EASY, seconds)
        },
    ),
)

private fun presetId(number: Int) = "94B73CEE-ED69-44C5-BFF2-%012d".format(Locale.ROOT, number)

private fun preset(
    number: Int, name: String, count: Int, hard: Step, recovery: Step,
    finalRecovery: Boolean = false, open: Boolean = false,
) = Workout(presetId(number), name, buildList {
    repeat(count) { index ->
        add(hard)
        if (finalRecovery || index < count - 1) add(recovery)
    }
}, open)
