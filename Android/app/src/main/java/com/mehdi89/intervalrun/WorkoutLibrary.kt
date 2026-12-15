package com.mehdi89.intervalrun

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

@Composable
internal fun Catalog(
    state: RunState, units: Units, position: LazyListState, setup: (Workout) -> Unit,
    create: () -> Unit, settings: () -> Unit, files: () -> Unit, goal: () -> Unit
) {
    val latest = state.runs.firstOrNull()?.workout
    val again = (state.custom + state.presets).find { it == latest }
    val featured = again ?: state.presets.first()
    LazyColumn(
        Modifier.fillMaxSize(), state = position, contentPadding = ScreenInset,
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Heading("Workouts", big = true, modifier = Modifier.weight(1f))
                RoundIcon(Icons.Rounded.FolderOpen, "Training files", action = files)
                RoundIcon(Icons.Rounded.Settings, "Settings", action = settings)
            }
        }
        item { Featured(featured, units, again != null) { setup(featured) } }
        item {
            LinkRow(Icons.Rounded.Flag,
                if (state.goalMeters > 0) "${units.target(state.goalMeters)} goal" else "Set a running goal",
                action = goal)
        }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Heading("My Workouts", modifier = Modifier.weight(1f))
                TextButton(create) { Icon(Icons.Rounded.Add, null); Text(" Create") }
            }
            if (state.custom.isEmpty()) {
                Panel { Hint("Create intervals or save a copy of a preset.") }
            }
        }
        items(state.custom) { workout ->
            LibraryRow(workout, state, units, -1) { setup(workout) }
        }
        item { Heading("Presets", modifier = Modifier.padding(top = 6.dp)) }
        item {
            Column(Modifier.clip(CardShape).background(CardBg)) {
                state.presets.forEachIndexed { index, workout ->
                    if (index > 0) HorizontalDivider(Modifier.padding(start = 72.dp), color = Track)
                    LibraryRow(workout, state, units, index) { setup(workout) }
                }
            }
        }
    }
}

@Composable
private fun Featured(workout: Workout, units: Units, again: Boolean, open: () -> Unit) {
    Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(26.dp)).background(Lime).clickable(role = Role.Button, onClick = open)) {
        if (!largeType) Canvas(Modifier.matchParentSize()) {
            val pin = Offset(size.width + 29.dp.toPx(), size.height / 2)
            rotate(31f, pin) {
                repeat(9) { i ->
                    val radius = (95 - i * 7).dp.toPx()
                    drawRoundRect(
                        Ink, Offset(pin.x - radius, -160.dp.toPx()),
                        Size(2 * radius, pin.y + 175.dp.toPx() + radius),
                        CornerRadius(radius), style = Stroke((if (i == 3) 5 else 2).dp.toPx())
                    )
                }
                val point = pin - Offset(74.dp.toPx(), 0f)
                drawCircle(Ink, 10.dp.toPx(), point)
                drawCircle(Color.White, 7.dp.toPx(), point)
            }
        }
        Column(
            Modifier.padding(start = 20.dp, top = 18.dp, bottom = 18.dp, end = if (largeType) 20.dp else 84.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(if (again) Icons.Rounded.Replay else Icons.Rounded.Bolt, null, Modifier.size(18.dp), tint = Ink)
                Text(if (again) "  RUN AGAIN" else "  QUICK START", fontWeight = FontWeight.Bold,
                    fontSize = 12.sp, letterSpacing = 1.sp, color = Ink)
            }
            Text(workout.name, fontWeight = FontWeight.Bold, style = MaterialTheme.typography.headlineMedium, color = Ink)
            Text(units.summary(workout), color = Ink)
            Spacer(Modifier.height(6.dp))
            Row(Modifier.clip(CircleShape).background(Ink).padding(horizontal = 18.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.PlayArrow, null)
                Text(" Set up run", fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun LibraryRow(workout: Workout, state: RunState, units: Units, index: Int, open: () -> Unit) {
    val (icon, color) = when (index) {
        0 -> Icons.Rounded.ViewWeek to Color(0xFFE2F998)
        1 -> Icons.Rounded.Terrain to Color(0xFFFFC78D)
        2 -> Icons.Rounded.GraphicEq to Color(0xFF95E6FF)
        3 -> Icons.Rounded.FastForward to Color(0xFF9EE7B2)
        4 -> Icons.Rounded.Shuffle to Color(0xFFCAB1FA)
        5 -> Icons.Rounded.ChangeHistory to Color(0xFFFFAFA3)
        else -> Icons.Rounded.Tune to Recovery
    }
    val points = remember(workout, state.runs) { progress(workout, state.runs) }
    Row(
        Modifier.fillMaxWidth().then(if (index < 0) Modifier.clip(CardShape) else Modifier)
            .background(CardBg).clickable(role = Role.Button, onClick = open).padding(14.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Icon(icon, null, Modifier.size(44.dp).clip(RoundedCornerShape(14.dp)).background(color).padding(8.dp), tint = Ink)
        Column(Modifier.weight(1f)) {
            Text(workout.name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Hint(units.summary(workout))
            progressSummary(points, units)?.let { Hint(it, Lime) }
        }
        Icon(Icons.Rounded.ChevronRight, null, tint = Muted)
    }
}

@Composable
internal fun SetupScreen(
    workout: Workout, coach: Coach, units: Units, onBack: () -> Unit, onEdit: () -> Unit, onStart: () -> Unit
) {
    val state = coach.state
    val custom = workout in state.custom
    val points = remember(workout, state.runs) { progress(workout, state.runs) }
    var delete by rememberSaveable { mutableStateOf(false) }
    Column {
        TopLine("Set up run", onBack) {
            RoundIcon(Icons.Rounded.Share, "Share workout") { coach.shareWorkout(workout) }
            if (custom) RoundIcon(Icons.Rounded.DeleteOutline, "Delete workout", Danger) { delete = true }
        }
        LazyColumn(
            Modifier.weight(1f), contentPadding = ScreenInset,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item {
                Heading(workout.name, big = true)
                Hint(units.summary(workout), Lime)
            }
            if (points.isNotEmpty()) item { ProgressPanel(workout, points, units) }
            item {
                LinkRow(Icons.Rounded.Edit, if (custom) "Edit workout" else "Customize a copy", action = onEdit)
            }
            item {
                Heading("Intervals")
                if (workout.open) Hint("These intervals repeat until you finish the run.")
                if (workout.steps.any { it.manual }) Hint("Tap Next to end a manual interval.")
                if (workout.steps.any { it.meters > 0 }) Hint("Distance intervals use precise location. You can also move on with Next.")
            }
            itemsIndexed(workout.steps) { index, step ->
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    StepLine(index, step, units)
                }
            }
        }
        BottomAction("Start run", Icons.Rounded.PlayArrow, action = onStart)
    }
    if (delete) ConfirmDelete("Delete workout?", "Past runs will stay in History.", { delete = false }) {
        coach.deleteWorkout(workout.id)
        onBack()
    }
}

@Composable
internal fun RowScope.StepLine(index: Int, step: Step, units: Units) {
    Box(Modifier.size(38.dp).clip(CircleShape).background(step.stage.tint), contentAlignment = Alignment.Center) {
        Text("${index + 1}", color = Ink, fontWeight = FontWeight.Bold, style = MaterialTheme.typography.labelLarge)
    }
    Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
        Text(step.stage.title, fontWeight = FontWeight.SemiBold)
        step.targetPace?.let { Hint("Target ${units.pace(it.toDouble())}/${units.name}") }
    }
    Text(units.trigger(step), fontWeight = FontWeight.Bold, color = step.stage.tint)
}

@Composable
internal fun LinkRow(icon: ImageVector, title: String, tint: Color = Lime, action: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(CardShape).background(CardBg)
            .clickable(role = Role.Button, onClick = action).padding(16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, null, tint = tint)
        Text(title, Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
        Icon(Icons.Rounded.ChevronRight, null, tint = Muted)
    }
}

@Composable
internal fun SettingsScreen(
    coach: Coach, units: Units, back: () -> Unit, files: () -> Unit, goal: () -> Unit
) {
    val state = coach.state
    val uriHandler = LocalUriHandler.current
    var showPolicyAddress by rememberSaveable { mutableStateOf(false) }
    val policy = "https://github.com/mehdi89/interval-run-app/blob/main/PRIVACY.md"
    Column {
        TopLine("Settings", back)
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(ScreenInset),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Heading("Distance & pace")
            Choices(listOf("Kilometres (km)", "Miles (mi)"), if (units.miles) 1 else 0) { coach.setMiles(it == 1) }
            Heading("Coaching")
            Panel {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Voice and tones", Modifier.weight(1f))
                    Switch(state.sound, coach::setSound)
                }
                Hint("Vibration stays on when sound is muted.")
            }
            LinkRow(Icons.Rounded.Flag, if (state.goalMeters == 0) "Set a running goal"
                else "Goal · ${units.target(state.goalMeters)}", action = goal)
            Heading("Your data")
            LinkRow(Icons.Rounded.FolderOpen, "Backup & restore", action = files)
            Hint("Your workouts and history stay on this device unless you export a file.")
            LinkRow(Icons.Rounded.Info, "Privacy policy", action = {
                try {
                    uriHandler.openUri(policy)
                } catch (_: IllegalArgumentException) {
                    showPolicyAddress = true
                }
            })
            if (showPolicyAddress) Hint("Read the privacy policy in a browser at $policy")
        }
    }
}

@Composable
internal fun FilesScreen(coach: Coach, back: () -> Unit) {
    Column {
        TopLine("Training files", back)
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(ScreenInset),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Heading("Backup & restore")
            LinkRow(Icons.Rounded.FileDownload, "Create backup", action = coach::exportData)
            Hint("This unencrypted file includes your workouts, run history, goal and settings. Keep it private.")
            LinkRow(Icons.Rounded.FileOpen, "Import from files", action = coach::importData)
            Hint("Review a shared workout or a backup before adding it to this device.")
            Heading("Share a workout")
            Hint("Choose a workout in Workouts, then tap Share. This sends the intervals without your run history.")
        }
    }
}

@Composable
internal fun GoalDialog(state: RunState, units: Units, dismiss: () -> Unit, save: (Int) -> Unit) {
    val current = state.goalMeters
    var input by rememberSaveable {
        mutableStateOf(if (current == 0) "5" else distanceInput(current, units))
    }
    val meters = if (input == distanceInput(current, units)) current else parseDistance(input, units)
    val goal = distanceGoal(meters, state.runs)
    AlertDialog(
        onDismissRequest = dismiss, title = { Text("Running goal") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Hint("Choose a distance to cover in a single run.")
                OutlinedTextField(
                    input, { input = it.take(10) }, Modifier.fillMaxWidth(), singleLine = true,
                    label = { Text("Distance (${units.name})") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal)
                )
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf(1, 3, 5, 10, 15).forEach {
                        FilterChip(selected = input == "$it", onClick = { input = "$it" },
                            label = { Text("$it ${units.name}") })
                    }
                }
                if (goal != null && meters <= 500_000) {
                    Hint("Longest run · ${units.distance(goal.longest)}")
                    GoalProgress(goal, units)
                } else Hint("Choose a distance up to ${units.target(500_000)}.", Danger)
                if (current != 0) TextButton(onClick = { save(0) }) { Text("Clear goal", color = Danger) }
            }
        },
        confirmButton = { TextButton(onClick = { save(meters) }, enabled = meters in 1..500_000) { Text("Save goal") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } }
    )
}

internal fun distanceInput(meters: Int, units: Units): String =
    "%.4f".format(java.util.Locale.ROOT, meters / units.metersPerUnit).trimEnd('0').trimEnd('.')

internal fun parseDistance(input: String, units: Units): Int {
    val number = input.replace(',', '.').toDoubleOrNull() ?: return 0
    if (number <= 0 || !number.isFinite()) return 0
    return (number * units.metersPerUnit).roundToInt()
}

@Composable
internal fun GoalProgress(goal: DistanceGoal, units: Units) {
    LinearProgressIndicator(
        progress = { goal.fraction }, Modifier.fillMaxWidth().height(7.dp).clip(CircleShape),
        color = if (goal.reached) Complete else Recovery, trackColor = Track
    )
    val detail = when {
        goal.reached -> "Goal reached · ${units.target(goal.target)}"
        goal.longest <= 0 -> "Record a run with GPS to set your starting point."
        else -> "${units.distance(goal.target - goal.longest)} to go"
    }
    Hint(detail, if (goal.reached) Complete else Recovery)
}
