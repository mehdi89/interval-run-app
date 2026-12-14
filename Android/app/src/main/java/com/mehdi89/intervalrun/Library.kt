package com.mehdi89.intervalrun

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import kotlin.math.abs
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.decodeFromStream
import kotlinx.serialization.json.encodeToStream

private const val LIBRARY_SCHEMA = "interval-run.android/v1"

/** A private Android library. Never used when sharing a workout. */
@Serializable
internal data class Library(
    val schema: String,
    val workouts: List<Workout>,
    val runs: List<Run>,
    val miles: Boolean,
    val sound: Boolean,
    val goalMeters: Int,
) {
    constructor(state: RunState) : this(
        LIBRARY_SCHEMA, state.custom, state.runs, state.miles, state.sound, state.goalMeters,
    )

    fun validated(): Library {
        require(schema == LIBRARY_SCHEMA && goalMeters in 0..500_000)
        require(workouts.map { it.id }.toSet().size == workouts.size)
        require(runs.map { it.id }.toSet().size == runs.size)
        for (workout in workouts) {
            require(workout.valid && validId(workout.id) && builtIns.none { it.id.equals(workout.id, true) })
        }
        for (run in runs) {
            require(validId(run.id) && run.started in 0..253402300799999L)
            require(run.workout.valid && validId(run.workout.id))
            require(run.splits.size in 1..MAX_STEPS && (run.workout.open || run.splits.size <= run.workout.steps.size))
            var seconds = 0.0
            var meters = 0.0
            for ((index, lap) in run.splits.withIndex()) {
                require(lap.step == run.workout.steps[index % run.workout.steps.size])
                require(lap.seconds >= 0 && lap.meters >= 0)
                if (lap.completed) {
                    require(lap.step.seconds == 0 || abs(lap.seconds - lap.step.seconds) < 1e-5)
                    require(lap.step.meters == 0 || abs(lap.meters - lap.step.meters) < 1e-5)
                }
                seconds += lap.seconds
                meters += lap.meters
            }
            require(seconds > 0 && seconds < 1e9 && meters.isFinite())
            require(run.samples.size <= MAX_SAMPLES)
            var previousSeconds = 0.0
            var previousMeters = 0.0
            for (sample in run.samples) {
                require(sample.seconds in previousSeconds..(seconds + 1e-5))
                require(sample.meters in previousMeters..(meters + 1e-5))
                require(sample.pace == null || sample.pace in (1000.0 / 12)..3600.0)
                previousSeconds = sample.seconds
                previousMeters = sample.meters
            }
        }
        return this
    }

    fun restore() = RunState(
        custom = workouts, runs = runs.sortedByDescending { it.started },
        miles = miles, sound = sound, goalMeters = goalMeters,
    )

    /** Import is additive. A modified local workout always wins an ID conflict. */
    fun mergedInto(current: RunState): RunState {
        validated()
        val customIds = current.custom.mapTo(hashSetOf()) { it.id }
        val runIds = current.runs.mapTo(hashSetOf()) { it.id }
        return current.copy(
            custom = workouts.filterNot { it.id in customIds } + current.custom,
            runs = (runs.filterNot { it.id in runIds } + current.runs).sortedByDescending { it.started },
            miles = miles, sound = sound, goalMeters = goalMeters,
        )
    }

    private fun validId(id: String): Boolean =
        id.length == 36 && UUID.fromString(id).toString().equals(id, ignoreCase = true)
}

internal data class LibraryRecovery(val library: RunState, val engine: Engine?, val readOnly: Boolean)

/** Accessed by a single IO executor. Each replacement is durable before the previous file is retired. */
@OptIn(ExperimentalSerializationApi::class)
internal class LibraryStore(directory: File) {
    private val library = File(directory, "library.json")
    private val checkpoint = File(directory, "active.json")

    fun load(): RunState = if (library.exists()) {
        library.inputStream().buffered().use { Json.decodeFromStream<Library>(it) }.validated().restore()
    } else RunState()

    // A live session needs writable storage. Preserve both files on any read failure.
    fun recover(now: Long): LibraryRecovery {
        val state = runCatching { load() }.getOrElse { return LibraryRecovery(RunState(), null, true) }
        val active = runCatching { loadCheckpoint(state)?.let { Engine(it, now) } }
        return LibraryRecovery(state, active.getOrNull(), active.isFailure)
    }

    fun loadCheckpoint(state: RunState): Checkpoint? {
        if (!checkpoint.exists()) return null
        val saved = checkpoint.inputStream().buffered().use { Json.decodeFromStream<Checkpoint>(it) }
        // The process can stop between committing a run and clearing its checkpoint.
        return saved.takeUnless { item -> state.runs.any { it.id == item.id } }
    }

    fun save(state: RunState) = replace(library, Library(state))

    fun checkpoint(value: Checkpoint?) {
        if (value == null) Files.deleteIfExists(checkpoint.toPath()) else replace(checkpoint, value)
    }

    private inline fun <reified T> replace(file: File, value: T) {
        val temporary = File(file.parentFile, file.name + ".tmp")
        try {
            FileOutputStream(temporary).use { stream ->
                val output = stream.buffered()
                Json.encodeToStream(value, output)
                output.flush()
                stream.fd.sync()
            }
            Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            temporary.delete()
        }
    }
}
