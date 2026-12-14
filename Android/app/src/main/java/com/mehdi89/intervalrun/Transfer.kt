package com.mehdi89.intervalrun

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private const val TRAINING_SCHEMA = "interval-run.training/v1"
private const val MAX_FILE = 16 * 1024 * 1024
private const val MAX_TRAINING = 1_000_000

internal data class ImportPreview(val state: RunState, val details: String)

internal object Transfer {
    fun export(state: RunState, output: OutputStream) {
        val data = Json.encodeToString(Library(state).validated()).encodeToByteArray()
        require(data.size <= MAX_FILE)
        output.write(data)
    }

    fun share(workout: Workout): ByteArray {
        require(workout.valid)
        val items = workout.steps.map { step ->
            Instruction(
                stage = step.stage.name.lowercase(), seconds = step.seconds.takeIf { it > 0 },
                metres = step.meters.takeIf { it > 0 }?.toDouble(),
                manual = true.takeIf { step.seconds == 0 && step.meters == 0 },
                paceSecondsPerKm = step.targetPace,
            )
        }
        // Apple readers allow 1,000 items per block and up to 10,000 expanded steps.
        val blocks = if (items.size <= 1000) items else items.chunked(1000).map {
            Instruction(repeat = 1, steps = it, finalRecovery = true)
        }
        val plan = Template("workout", workout.name, blocks, open = workout.open)
        val file = Training(TRAINING_SCHEMA, "workout", workout.name, workouts = listOf(plan))
        val bytes = Json.encodeToString(file).encodeToByteArray()
        require(bytes.size <= MAX_TRAINING)
        return bytes
    }

    fun preview(input: InputStream, current: RunState): ImportPreview {
        val bytes = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            val count = input.read(buffer)
            if (count <= 0) break
            require(bytes.size() + count <= MAX_FILE)
            bytes.write(buffer, 0, count)
        }
        val text = bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
        limitNesting(text)
        val library = try {
            Json.decodeFromString<Library>(text)
        } catch (_: IllegalArgumentException) {
            require(bytes.size() <= MAX_TRAINING)
            return Json.decodeFromString<Training>(text).preview(current)
        }
        val merged = library.mergedInto(current)
        return ImportPreview(merged, buildString {
            append("Add ${merged.custom.size - current.custom.size} workouts and ")
            append("${merged.runs.size - current.runs.size} runs. Existing items stay unchanged.\n\n")
            append("Restore ${if (merged.miles) "miles" else "kilometers"}, ")
            append("sound ${if (merged.sound) "on" else "off"} and ")
            append(if (merged.goalMeters == 0) "clear the distance goal." else "a goal of ${merged.goalMeters} m.")
        })
    }

    private fun limitNesting(text: String) {
        var escaped = false
        var quoted = false
        var depth = 0
        for (char in text) {
            when {
                escaped -> escaped = false
                quoted && char.code == 92 -> escaped = true
                char == '"' -> quoted = !quoted
                quoted -> continue
                char == '[' || char == '{' -> require(++depth <= 20)
                char == ']' || char == '}' -> require(--depth >= 0)
            }
        }
        require(depth == 0 && !quoted)
    }
}

@Serializable
private data class Training(
    val schema: String, val kind: String, val title: String,
    val author: String? = null, val audience: String? = null, val equipment: String? = null,
    val notes: String? = null, val base: String? = null, val workouts: List<Template>? = null,
    val schedule: List<Slot>? = null, val targetMetres: Double? = null, val aim: String? = null,
) {
    fun preview(current: RunState): ImportPreview {
        require(schema == TRAINING_SCHEMA && title.isNotBlank())
        if (kind == "goal") {
            require(aim == "finish" && workouts == null && schedule == null && targetMetres != null)
            require(targetMetres in 100.0..500_000.0 && targetMetres % 1 == 0.0)
            val goal = targetMetres.toInt()
            return ImportPreview(current.copy(goalMeters = goal), "Replace your current distance goal with $goal m?")
        }
        require(workouts != null && workouts.size in 1..100 && targetMetres == null && aim == null)
        val ids = workouts.map { it.id }.toSet()
        require(ids.size == workouts.size && ids.all { it.isNotBlank() && it.length <= 64 })
        if (kind == "workout") {
            require(workouts.size == 1 && schedule == null && base == null)
        } else {
            require(kind == "plan" || (kind == "revision" && !base.isNullOrBlank()))
            require(schedule != null && schedule.size in 1..364 && schedule.map { it.workout }.toSet() == ids)
            require(schedule.all { it.week in 1..52 && it.day in 1..7 })
            require(schedule.map { it.week to it.day }.toSet().size == schedule.size)
        }
        var budget = 25_000
        val incoming = workouts.map { item ->
            val workout = item.expand()
            budget -= workout.steps.size
            require(budget >= 0)
            workout
        }
        val added = incoming.distinctBy { Triple(it.name, it.steps, it.open) }.filter { item ->
            (current.custom + current.presets).none { it.name == item.name && it.steps == item.steps && it.open == item.open }
        }
        val message = buildString {
            append("Add ${added.size} workouts to your library. Matching workouts are skipped.")
            if (added.isNotEmpty()) append(added.take(4).joinToString("\n", prefix = "\n\n") { it.name })
            if (schedule != null) append("\n\nOnly workouts are imported. The schedule stays in the file.")
        }
        return ImportPreview(current.copy(custom = added + current.custom), message)
    }
}

@Serializable
private data class Slot(val week: Int, val day: Int, val workout: String)

@Serializable
private data class Template(
    val id: String, val name: String, val blocks: List<Instruction>,
    val warmupSec: Int = 0, val cooldownSec: Int = 0, val open: Boolean = false,
) {
    fun expand(): Workout {
        require(warmupSec in 0..86_400 && cooldownSec in 0..86_400)
        require(!open || (warmupSec == 0 && cooldownSec == 0))
        val steps = buildList {
            if (warmupSec > 0) add(Step(Stage.WARMUP, warmupSec))
            addAll(expandBlocks(blocks, 0))
            if (cooldownSec > 0) add(Step(Stage.COOLDOWN, cooldownSec))
        }
        return Workout(UUID.randomUUID().toString(), name, steps, open).also { require(it.valid) }
    }
}

@Serializable
private data class Instruction(
    val stage: String? = null, val seconds: Int? = null, val metres: Double? = null,
    val manual: Boolean? = null, val paceSecondsPerKm: Int? = null,
    val repeat: Int? = null, val steps: List<Instruction>? = null, val finalRecovery: Boolean? = null,
)

private fun expandBlocks(items: List<Instruction>, depth: Int): List<Step> = buildList {
    require(depth <= 5 && items.size in 1..1000)
    for (item in items) {
        with(item) {
            if (repeat != null) {
                require(repeat in 1..1000 && steps != null && finalRecovery != null)
                require(stage == null && seconds == null && metres == null && manual == null && paceSecondsPerKm == null)
                val body = expandBlocks(steps, depth + 1)
                val omit = !finalRecovery && steps.last().stage in listOf("easy", "walk")
                require(size + repeat * body.size - (if (omit) 1 else 0) <= MAX_STEPS)
                repeat(repeat) { addAll(body) }
                if (omit) removeAt(lastIndex)
            } else {
                require(stage != null && steps == null && finalRecovery == null)
                require(listOfNotNull(seconds, metres, manual).size == 1 && manual != false)
                require(seconds == null || seconds > 0)
                require(metres == null || (metres in 1.0..1_000_000.0 && metres % 1 == 0.0))
                add(Step(Stage.valueOf(stage.uppercase()), seconds ?: 0, metres?.toInt() ?: 0, paceSecondsPerKm))
            }
        }
        require(size <= MAX_STEPS)
    }
    require(isNotEmpty())
}
