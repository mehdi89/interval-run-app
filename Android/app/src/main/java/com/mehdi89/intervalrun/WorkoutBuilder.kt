package com.mehdi89.intervalrun

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import java.util.UUID
import kotlin.math.roundToInt

// Save only the draft, never an entire history or a GPS trace in the activity bundle.
private val stepsSaver = Saver<List<Step>, IntArray>(
    save = { steps ->
        IntArray(steps.size * 4) { i ->
            val step = steps[i / 4]
            when (i % 4) {
                0 -> step.stage.ordinal
                1 -> step.seconds
                2 -> step.meters
                else -> step.targetPace ?: 0
            }
        }
    },
    restore = { values ->
        List(values.size / 4) { i ->
            val n = i * 4
            Step(Stage.entries[values[n]], values[n + 1], values[n + 2], values[n + 3].takeIf { it > 0 })
        }
    }
)

internal fun repeatingBlock(steps: List<Step>): List<Step> {
    for (n in 1..steps.size / 2) {
        if (steps.size % n == 0 && steps.indices.all { steps[it] == steps[it % n] }) return steps.take(n)
    }
    return steps
}

@Composable
internal fun WorkoutBuilder(
    source: Workout?, editing: Boolean, units: Units, onBack: () -> Unit, onSave: (Workout) -> Unit
) {
    val id = rememberSaveable { if (editing) requireNotNull(source).id else UUID.randomUUID().toString() }
    var name by rememberSaveable {
        mutableStateOf(when {
            source == null -> ""
            editing -> source.name
            else -> "${source.name} copy"
        })
    }
    var steps by rememberSaveable(stateSaver = stepsSaver) {
        mutableStateOf(if (source == null) listOf(Step(Stage.HARD, 60), Step(Stage.EASY, 30))
            else if (source.open) source.steps else repeatingBlock(source.steps))
    }
    var rounds by rememberSaveable { mutableIntStateOf(if (source == null) 4 else source.steps.size / steps.size) }
    var open by rememberSaveable { mutableStateOf(source?.open == true) }
    var focus by rememberSaveable { mutableIntStateOf(-1) }
    var exit by rememberSaveable { mutableStateOf(false) }
    val count = if (open) 1 else rounds
    val expanded = remember(steps, count) {
        if (count <= MAX_STEPS / steps.size) List(count * steps.size) { steps[it % steps.size] }
        else emptyList()
    }
    val candidate = Workout(id, name.trim(), expanded, open)
    BackHandler { exit = true }
    Column {
        TopLine(if (editing) "Edit workout" else "Create workout", { exit = true })
        LazyColumn(
            Modifier.weight(1f), contentPadding = ScreenInset,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item {
                OutlinedTextField(
                    name, { name = it.take(200) }, Modifier.fillMaxWidth(),
                    label = { Text("Workout name") }, singleLine = true
                )
            }
            item {
                Panel {
                    Choices(listOf("Rounds", "Open"), if (open) 1 else 0) { open = it == 1 }
                    if (open) Hint("Repeat the sequence until you finish.")
                    else Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Repeat", Modifier.weight(1f))
                        IconButton(onClick = { rounds-- }, enabled = rounds > 1) { Icon(Icons.Rounded.Remove, "Fewer rounds") }
                        Text("$rounds", fontWeight = FontWeight.Bold)
                        IconButton(onClick = { rounds++ }, enabled = rounds < MAX_STEPS / steps.size) {
                            Icon(Icons.Rounded.Add, "More rounds")
                        }
                    }
                    if (expanded.isEmpty()) Hint("Reduce the rounds to stay within $MAX_STEPS intervals.", Danger)
                    else Hint(units.summary(candidate), Lime)
                }
            }
            item {
                Heading("One round")
                Hint("Tap an interval to change its effort, length or target pace.")
            }
            itemsIndexed(steps) { index, step ->
                Row(
                    Modifier.fillMaxWidth().clip(CardShape).background(CardBg)
                        .clickable(role = Role.Button) { focus = index }.padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    StepLine(index, step, units)
                    Icon(Icons.Rounded.ChevronRight, null)
                }
            }
            if (steps.size < MAX_STEPS) item {
                LinkRow(Icons.Rounded.Add, "Add interval") { focus = steps.size }
            }
            if (source != null && !editing) item { Hint("Saving a copy keeps the preset unchanged.") }
        }
        BottomAction("Save workout", Icons.Rounded.Check, candidate.valid) { onSave(candidate) }
    }
    if (exit) AlertDialog(
        onDismissRequest = { exit = false }, title = { Text("Discard changes?") },
        dismissButton = { TextButton({ exit = false }) { Text("Keep editing") } },
        confirmButton = { TextButton(onBack) { Text("Discard", color = Danger) } }
    )
    if (focus in 0..steps.size) {
        val index = focus
        fun change(update: MutableList<Step>.() -> Unit) {
            steps = steps.toMutableList().apply(update)
            focus = -1
        }
        IntervalDialog(index, steps, units, cancel = { focus = -1 }, save = { new ->
            change { if (index < size) set(index, new) else add(new) }
        }, remove = { change { removeAt(index) } },
            move = { direction -> change { add(index + direction, removeAt(index)) } },
            duplicate = { change { add(index, get(index)) } })
    }
}

@Composable
private fun IntervalDialog(
    index: Int, steps: List<Step>, units: Units, cancel: () -> Unit, save: (Step) -> Unit,
    remove: () -> Unit, move: (Int) -> Unit, duplicate: () -> Unit
) {
    val original = steps.getOrNull(index)
    val step = original ?: Step(Stage.HARD, 60)
    var stage by rememberSaveable { mutableStateOf(step.stage) }
    var kind by rememberSaveable { mutableIntStateOf(if (step.manual) 2 else if (step.meters > 0) 1 else 0) }
    var minutes by rememberSaveable { mutableStateOf("${step.seconds / 60}") }
    var seconds by rememberSaveable { mutableStateOf("${step.seconds % 60}") }
    var distance by rememberSaveable { mutableStateOf(distanceInput(step.meters.takeIf { it > 0 } ?: 1000, units)) }
    val initialPace = ((step.targetPace ?: 0) * units.paceScale).roundToInt()
    var paceMinutes by rememberSaveable { mutableStateOf(if (initialPace == 0) "" else "${initialPace / 60}") }
    var paceSeconds by rememberSaveable { mutableStateOf(if (initialPace == 0) "" else "${initialPace % 60}") }
    val time = readTime(minutes, seconds)
    val meters = parseDistance(distance, units)
    val pace = readTime(paceMinutes, paceSeconds)
    val target = when {
        paceMinutes.isBlank() && paceSeconds.isBlank() -> null
        pace == initialPace && step.targetPace != null -> step.targetPace
        else -> (pace / units.paceScale).roundToInt()
    }
    val result = Step(stage, if (kind == 0) time else 0, if (kind == 1) meters else 0, target)
    val valid = result.valid && (kind == 2 || !result.manual)
    AlertDialog(
        onDismissRequest = cancel, title = { Text(if (original == null) "Add interval" else "Interval ${index + 1}") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Choices(Stage.entries.map { it.shortName }, stage.ordinal) { stage = Stage.entries[it] }
                Choices(listOf("Time", "Distance", "Manual"), kind) { kind = it }
                when (kind) {
                    0 -> TimeInputs(minutes, seconds, { minutes = it }, { seconds = it })
                    1 -> {
                        OutlinedTextField(
                            distance, { distance = it.take(10) }, Modifier.fillMaxWidth(), singleLine = true,
                            label = { Text("Distance (${units.name})") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal)
                        )
                        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            listOf(200, 400, 800, 1000, 2000, 3000, 5000).forEach { option ->
                                FilterChip(meters == option, { distance = distanceInput(option, units) },
                                    label = { Text(units.target(option)) })
                            }
                        }
                    }
                    else -> Hint("Tap Next when you’re ready to switch.")
                }
                Hint("Target pace · min/${units.name} (optional)")
                TimeInputs(paceMinutes, paceSeconds, { paceMinutes = it }, { paceSeconds = it })
                if (!valid) Hint("Use a positive length and pace, with seconds below 60.", Danger)
                if (original != null) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    IconButton({ move(-1) }, enabled = index > 0) { Icon(Icons.Rounded.ArrowUpward, "Move up") }
                    IconButton({ move(1) }, enabled = index < steps.lastIndex) { Icon(Icons.Rounded.ArrowDownward, "Move down") }
                    IconButton(duplicate, enabled = steps.size < MAX_STEPS) { Icon(Icons.Rounded.ContentCopy, "Duplicate") }
                    IconButton(remove, enabled = steps.size > 1) { Icon(Icons.Rounded.DeleteOutline, "Remove interval") }
                }
            }
        },
        confirmButton = { TextButton({ save(result) }, enabled = valid) { Text(if (original == null) "Add" else "Done") } },
        dismissButton = { TextButton(cancel) { Text("Cancel") } }
    )
}

private fun readTime(minutes: String, seconds: String): Int {
    val sec = seconds.toIntOrNull() ?: 0
    return if (sec > 59) -1 else (minutes.toIntOrNull() ?: 0) * 60 + sec
}

@Composable
private fun TimeInputs(minutes: String, seconds: String, setMinutes: (String) -> Unit, setSeconds: (String) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(minutes, { setMinutes(it.filter(Char::isDigit).take(4)) }, Modifier.weight(1f),
            singleLine = true, label = { Text("Min") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
        OutlinedTextField(seconds, { setSeconds(it.filter(Char::isDigit).take(2)) }, Modifier.weight(1f),
            singleLine = true, label = { Text("Sec") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
    }
}
