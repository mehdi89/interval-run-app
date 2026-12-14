package com.mehdi89.intervalrun

import java.util.UUID
import kotlinx.serialization.Serializable

@Serializable
internal data class Checkpoint(
    val id: String, val started: Long, val workout: Workout,
    val splits: List<Split>, val samples: List<Sample>, val elapsed: Double, val meters: Double,
    val gpsEnabled: Boolean = false,
)

/**
 * All timestamps except started are monotonic milliseconds including sleep.
 * A restart always recovers paused, without guessing at missing time or distance.
 */
internal class Engine private constructor(
    private val id: String,
    val workout: Workout,
    private val started: Long,
    now: Long,
    checkpoint: Checkpoint?,
    private val gpsEnabled: Boolean,
) {
    constructor(workout: Workout, started: Long, now: Long, gpsEnabled: Boolean = true) :
        this(UUID.randomUUID().toString(), workout, started, now, null, gpsEnabled)
    constructor(checkpoint: Checkpoint, now: Long) :
        this(checkpoint.id, checkpoint.workout, checkpoint.started, now, checkpoint, checkpoint.gpsEnabled)

    private val splits = checkpoint?.splits.orEmpty().toMutableList()
    private val samples = checkpoint?.samples.orEmpty().toMutableList()
    private var startSeconds = splits.sumOf { it.seconds }
    private var startMeters = splits.sumOf { it.meters }
    private var elapsed = checkpoint?.elapsed ?: 0.0
    private var meters = checkpoint?.meters ?: 0.0
    private var anchor = now
    private var activeBase = elapsed
    private var lastFix: Long? = null
    private var pace: Double? = null
    private var splitSnapshot = splits.toList()
    private var sampleSnapshot = samples.toList()
    var paused = checkpoint != null
        private set
    var finished = false
        private set

    init {
        require(workout.valid && splits.size < MAX_STEPS && (workout.open || splits.size < workout.steps.size))
        require(elapsed.isFinite() && meters.isFinite() && elapsed >= 0 && meters >= 0)
        require(elapsed + 1e-6 >= startSeconds && meters + 1e-6 >= startMeters)
        if (paused) loseSignal()
    }

    private val index get() = splits.size % workout.steps.size
    private val step get() = workout.steps[index]
    private val stepSeconds get() = (elapsed - startSeconds).coerceAtLeast(0.0)
    private val stepMeters get() = (meters - startMeters).coerceAtLeast(0.0)

    fun live(): Live? {
        if (finished) return null
        refreshSnapshots()
        return Live(workout, index, step, elapsed, meters, stepSeconds, stepMeters, splitSnapshot,
            sampleSnapshot, pace, paused, lastFix != null, gpsEnabled)
    }

    fun checkpoint(): Checkpoint {
        check(!finished)
        refreshSnapshots()
        return Checkpoint(id, started, workout, splitSnapshot, sampleSnapshot, elapsed, meters, gpsEnabled)
    }

    fun result(): Run? {
        if (!finished || elapsed <= 0.0) return null
        refreshSnapshots()
        return Run(id, workout, started, splitSnapshot, sampleSnapshot)
    }

    private fun refreshSnapshots() {
        if (splits.size != splitSnapshot.size) splitSnapshot = splits.toList()
        if (samples.size != sampleSnapshot.size) sampleSnapshot = samples.toList()
    }

    fun tick(now: Long, reading: Reading? = null) {
        if (paused || finished || now < anchor) return
        val time = activeBase + (now - anchor) / 1000.0
        if (time < elapsed) return
        if (lastFix?.let { now - it > GAP_MS } == true) loseSignal()
        val fix = reading?.takeIf { gpsEnabled && it.delta.isFinite() && it.delta >= 0 }
        val endMeters = meters + (fix?.delta ?: 0.0)
        // Interpolate only within this update. One delayed callback can close many steps.
        while (!finished) {
            val endTime = startSeconds + step.seconds
            val endDistance = startMeters + step.meters
            when {
                step.seconds > 0 && time >= endTime -> {
                    if (time > elapsed) meters += (endMeters - meters) * (endTime - elapsed) / (time - elapsed)
                    elapsed = endTime
                }
                step.meters > 0 && endMeters >= endDistance -> {
                    if (endMeters > meters) elapsed += (time - elapsed) * (endDistance - meters) / (endMeters - meters)
                    meters = endDistance
                }
                else -> {
                    elapsed = time
                    meters = endMeters
                    break
                }
            }
            close(true)
        }
        if (fix != null) {
            lastFix = now
            pace = fix.pace?.takeIf { it in (1000.0 / 12)..3600.0 }
            appendSample(pace)
        }
    }

    fun togglePause(now: Long) {
        if (finished) return
        if (!paused) {
            tick(now)
            loseSignal()
        } else {
            activeBase = elapsed
            anchor = now
        }
        paused = !paused
    }

    fun next(now: Long) {
        val before = splits.size
        tick(now)
        // A tap on an expiring interval must not skip the one that just began.
        if (!finished && before == splits.size) close(step.seconds == 0 && step.meters == 0)
    }

    fun finish(now: Long) {
        tick(now)
        if (!finished && (stepSeconds > 0 || stepMeters > 0)) close(step.seconds == 0 && step.meters == 0)
        finished = true
    }

    fun loseSignal() {
        lastFix = null
        pace = null
        if (samples.lastOrNull()?.pace != null) appendSample(null)
    }

    private fun appendSample(value: Double?) {
        // Preserve gaps while bounding the size of long-running sessions.
        if (samples.size >= MAX_SAMPLES) {
            val reduced = samples.chunked(2) { pair -> pair.firstOrNull { it.pace == null } ?: pair.last() }
            samples.clear()
            samples.addAll(reduced)
            sampleSnapshot = emptyList()
        }
        samples.add(Sample(elapsed, meters, value))
    }

    private fun close(completed: Boolean) {
        splits.add(Split(step, stepSeconds, stepMeters, completed))
        startSeconds = elapsed
        startMeters = meters
        finished = splits.size >= MAX_STEPS || (!workout.open && splits.size == workout.steps.size)
    }
}

internal const val MAX_SAMPLES = 14_400
internal const val GAP_MS = 15_000L
internal data class Reading(val delta: Double, val pace: Double?)

/** Only the current location anchor lives in memory. Coordinates never enter a run or a backup. */
internal class DistanceFilter<T>(private val distance: (T, T) -> Double) {
    private var anchor: T? = null
    private var anchorTime = 0L
    private var latest = -1L

    fun reset() {
        anchor = null
        latest = -1L
    }

    fun fix(point: T, time: Long, now: Long, accuracy: Double, speed: Double?): Reading? {
        if (time <= latest || now - time !in 0..5_000 || accuracy !in 0.0..30.0) return null
        latest = time
        val previous = anchor
        val dt = (time - anchorTime) / 1000.0
        val movement = speed?.takeIf { it in 0.0..12.0 }
        val reportedPace = movement?.takeIf { it >= 1000.0 / 3600 }?.let { 1000.0 / it }
        if (previous == null || time - anchorTime > GAP_MS) {
            anchor = point
            anchorTime = time
            return Reading(0.0, reportedPace)
        }
        val delta = distance(previous, point)
        if (!delta.isFinite() || delta < 0 || delta > 12.0 * dt) return null
        // Reject stationary drift without throwing away slow walkers' small increments.
        if (movement != null && movement < 0.25) {
            anchor = point
            anchorTime = time
            return Reading(0.0, null)
        }
        val floor = if (movement == null) (accuracy * 0.55).coerceIn(2.0, 8.0) else 1.0
        if (delta < floor) return Reading(0.0, reportedPace)
        anchor = point
        anchorTime = time
        return Reading(delta, reportedPace ?: (1000.0 * dt / delta).takeIf { it <= 3600 })
    }
}
