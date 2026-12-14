package com.mehdi89.intervalrun

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.DirectionsRun
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal val Lime = Color(0xFFCBFA4E)
internal val Recovery = Color(0xFF76BDFF)
internal val Complete = Color(0xFF44DA73)
internal val Danger = Color(0xFFFF9189)
internal val Ink = Color(0xFF090A0A)
internal val CardBg = Color(0xFF1D1E20)
internal val Muted = Color(0xFFBBBBBF)
internal val Track = Color(0xFF36373A)
internal val ScreenInset = PaddingValues(horizontal = 18.dp, vertical = 12.dp)
internal val CardShape = RoundedCornerShape(22.dp)
internal val Stage.tint get() = when (this) {
    Stage.HARD -> Lime
    Stage.EASY -> Recovery
    Stage.WALK -> Color(0xFFD2D3D5)
    Stage.WARMUP -> Color(0xFFFFB465)
    Stage.COOLDOWN -> Color(0xFFC8A3FF)
}
internal val largeType: Boolean @Composable get() = LocalDensity.current.fontScale > 1.25f

private val RunColors = darkColorScheme(
    primary = Lime, onPrimary = Ink, secondary = Recovery, onSecondary = Ink,
    surface = Ink, onSurface = Color.White, surfaceVariant = CardBg, onSurfaceVariant = Muted,
    background = Color.Black, onBackground = Color.White, error = Danger,
    surfaceContainerHigh = CardBg, primaryContainer = Lime, onPrimaryContainer = Ink
)

@Composable
internal fun IntervalApp(coach: Coach) {
    MaterialTheme(colorScheme = RunColors) {
        Surface(color = RunColors.background, contentColor = RunColors.onBackground) {
            RunScreens(coach)
        }
    }
}

@Composable
private fun RunScreens(coach: Coach) {
    Box(Modifier.fillMaxSize()) {
        val state = coach.state
        val units = Units(state.miles)
        var history by rememberSaveable { mutableStateOf(coach.initialHistory) }
        var settings by rememberSaveable { mutableStateOf(false) }
        var showGoal by rememberSaveable { mutableStateOf(false) }
        var files by rememberSaveable { mutableStateOf(false) }
        var editor by rememberSaveable { mutableStateOf(false) }
        var workoutId by rememberSaveable { mutableStateOf<String?>(null) }
        var allRuns by rememberSaveable { mutableStateOf(false) }
        val catalogPosition = rememberLazyListState()
        val historyPosition = rememberLazyListState()
        val allRunsPosition = rememberLazyListState()
        var period by rememberSaveable { mutableStateOf(Period.WEEKS) }
        var filterId by rememberSaveable { mutableStateOf<String?>(null) }
        val workout = state.presets.find { it.id == workoutId } ?: state.custom.find { it.id == workoutId }
        val back: () -> Unit = {
            when {
                state.selected != null -> coach.select(null)
                files -> files = false
                settings -> settings = false
                workoutId != null -> workoutId = null
                allRuns -> allRuns = false
                else -> history = false
            }
        }
        BackHandler(enabled = state.live == null && (
            state.selected != null || history || settings || files || workoutId != null
        )) { back() }

        Box(
            Modifier.fillMaxSize().background(if (state.live != null) Ink else Color.Black)
                .safeDrawingPadding().imePadding(), contentAlignment = Alignment.TopCenter
        ) {
            Box(Modifier.widthIn(max = 640.dp).fillMaxSize()) {
                when {
                    state.live != null -> LiveRun(coach, state.live, units)
                    state.selected != null -> RunReport(coach, state.selected, units, back)
                    files -> FilesScreen(coach, back)
                    settings -> SettingsScreen(coach, units, back, { files = true }, { showGoal = true })
                    editor -> WorkoutBuilder(
                        workout, workout in state.custom, units,
                        onBack = { editor = false },
                        onSave = { plan ->
                            coach.save(plan)
                            if (plan in coach.state.custom) {
                                editor = false
                                workoutId = null
                            }
                        }
                    )
                    workout != null -> SetupScreen(
                        workout, coach, units,
                        onBack = back, onEdit = { editor = true },
                        onStart = {
                            coach.start(workout)
                            workoutId = null
                        }
                    )
                    allRuns -> RunList(
                        state.runs, units, allRunsPosition, filterId, { filterId = it }, back, coach::select
                    )
                    else -> Column {
                        Box(Modifier.weight(1f)) {
                            if (history) {
                                HistoryScreen(
                                    state, units, historyPosition, period, { period = it },
                                    { allRuns = true }, { showGoal = true }, coach::select
                                )
                            } else {
                                Catalog(
                                    state, units, catalogPosition, { workoutId = it.id }, { editor = true },
                                    { settings = true }, { files = true }, { showGoal = true }
                                )
                            }
                        }
                        Tabs(history) { history = it }
                    }
                }
            }
        }
        if (showGoal) GoalDialog(state, units, { showGoal = false }) {
            coach.setGoal(it)
            showGoal = false
        }
        state.notice?.let { message ->
            AlertDialog(
                onDismissRequest = coach::dismissNotice,
                title = { Text("Interval Run") }, text = { Text(message) },
                confirmButton = { TextButton(onClick = coach::dismissNotice) { Text("OK") } }
            )
        }
    }
}

@Composable
private fun Tabs(history: Boolean, select: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 6.dp),
        horizontalArrangement = Arrangement.Center
    ) {
        Row(Modifier.clip(CircleShape).background(CardBg).padding(5.dp)) {
            listOf(false, true).forEach { item ->
                val active = item == history
                val color = if (active) Lime else Color.White
                Column(
                    Modifier.clip(CircleShape).background(if (active) Track else Color.Transparent)
                        .semantics { selected = active }
                        .clickable(role = Role.Tab) { select(item) }
                        .widthIn(min = 104.dp).padding(horizontal = 14.dp, vertical = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Icon(if (item) Icons.Rounded.Schedule else Icons.AutoMirrored.Rounded.DirectionsRun, null, tint = color)
                    Text(if (item) "History" else "Workouts", color = color, style = MaterialTheme.typography.labelMedium)
                }
            }
        }
    }
}

@Composable
internal fun Panel(
    modifier: Modifier = Modifier, color: Color = CardBg,
    content: @Composable ColumnScope.() -> Unit
) {
    Column(
        modifier.fillMaxWidth().clip(CardShape).background(color).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp), content = content
    )
}

@Composable
internal fun Heading(title: String, modifier: Modifier = Modifier, big: Boolean = false) {
    Text(
        title, modifier.semantics { heading() },
        style = if (big) MaterialTheme.typography.headlineLarge else MaterialTheme.typography.titleLarge,
        fontWeight = FontWeight.Bold
    )
}

@Composable
internal fun Hint(text: String, color: Color = Muted) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = color)
}

@Composable
internal fun RoundIcon(
    icon: ImageVector, label: String, tint: Color = Lime, action: () -> Unit
) {
    IconButton(
        onClick = action,
        colors = IconButtonDefaults.iconButtonColors(containerColor = CardBg, contentColor = tint)
    ) { Icon(icon, label) }
}

@Composable
internal fun TopLine(title: String, back: () -> Unit, actions: @Composable RowScope.() -> Unit = {}) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        RoundIcon(Icons.AutoMirrored.Rounded.ArrowBack, "Back", action = back)
        Text(
            title, Modifier.weight(1f).padding(horizontal = 8.dp).semantics { heading() },
            style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold
        )
        actions()
    }
}

@Composable
internal fun ActionButton(
    title: String, modifier: Modifier = Modifier, icon: ImageVector? = null,
    color: Color = Lime, enabled: Boolean = true, action: () -> Unit
) {
    Button(
        action, modifier.heightIn(min = 56.dp), enabled = enabled,
        colors = ButtonDefaults.buttonColors(
            containerColor = color, contentColor = if (color == CardBg || color == Ink) Color.White else Ink
        ), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 12.dp)
    ) {
        if (icon != null && !largeType) {
            Icon(icon, null)
            Spacer(Modifier.width(6.dp))
        }
        Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
    }
}

@Composable
internal fun BottomAction(title: String, icon: ImageVector? = null, enabled: Boolean = true, action: () -> Unit) {
    ActionButton(title, Modifier.padding(horizontal = 18.dp, vertical = 10.dp).fillMaxWidth(), icon,
        enabled = enabled, action = action)
}

@Composable
internal fun Choices(options: List<String>, chosen: Int, select: (Int) -> Unit) {
    val scroll = largeType || options.size > 3
    val shape = RoundedCornerShape(24.dp)
    Row(
        Modifier.fillMaxWidth().clip(shape).background(Track.copy(alpha = 0.65f))
            .then(if (scroll) Modifier.horizontalScroll(rememberScrollState()) else Modifier)
    ) {
        options.forEachIndexed { index, label ->
            val active = chosen == index
            Box(
                (if (scroll) Modifier.widthIn(min = 74.dp) else Modifier.weight(1f))
                    .heightIn(min = 48.dp).padding(3.dp).clip(shape)
                    .background(if (active) Color(0xFF57595F) else Color.Transparent)
                    .semantics { selected = active }.clickable(role = Role.RadioButton) { select(index) }
                    .padding(horizontal = 6.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(label, style = MaterialTheme.typography.labelLarge, textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
internal fun Stats(vararg entries: Pair<String, String>) {
    @Composable fun Stat(entry: Pair<String, String>, modifier: Modifier = Modifier) {
        Column(modifier.semantics(mergeDescendants = true) {}) {
            Text(entry.first, style = MaterialTheme.typography.labelMedium, color = Muted)
            Text(entry.second, fontSize = 17.sp, fontWeight = FontWeight.Bold)
        }
    }
    if (largeType) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { entries.forEach { Stat(it) } }
    else Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        entries.forEach { Stat(it, Modifier.weight(1f)) }
    }
}

@Composable
internal fun ConfirmDelete(
    title: String, description: String, cancel: () -> Unit, confirm: () -> Unit
) {
    AlertDialog(
        onDismissRequest = cancel, title = { Text(title) }, text = { Text(description) },
        dismissButton = { TextButton(onClick = cancel) { Text("Cancel") } },
        confirmButton = { TextButton(onClick = confirm) { Text("Delete", color = Danger) } }
    )
}
