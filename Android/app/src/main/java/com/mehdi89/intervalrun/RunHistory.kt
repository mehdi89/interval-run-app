package com.mehdi89.intervalrun

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.time.Instant
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
internal fun HistoryScreen(
    state: RunState, units: Units, position: LazyListState, period: Period, choose: (Period) -> Unit,
    allRuns: () -> Unit, editGoal: () -> Unit, select: (Run) -> Unit
) {
    val goal = remember(state.goalMeters, state.runs) { distanceGoal(state.goalMeters, state.runs) }
    LazyColumn(
        Modifier.fillMaxSize(), state = position, contentPadding = ScreenInset,
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Heading("History", big = true, modifier = Modifier.weight(1f))
                TextButton(allRuns) { Text("All runs"); Icon(Icons.Rounded.ChevronRight, null) }
            }
        }
        item { Choices(Period.entries.map { it.title }, period.ordinal) { choose(Period.entries[it]) } }
        item {
            val now by produceState(Instant.now()) {
                while (true) {
                    delay(60_000)
                    value = Instant.now()
                }
            }
            val data = remember(state.runs, period, now) { overview(state.runs, period, now) }
            OverviewPanel(data, period, units)
        }
        item {
            if (goal == null) LinkRow(Icons.Rounded.Flag, "Set a running goal", action = editGoal)
            else Panel(Modifier.clip(CardShape).clickable(role = Role.Button, onClick = editGoal)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Rounded.TrackChanges, null)
                    Text("  ${units.target(goal.target)} goal", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold)
                    Icon(Icons.Rounded.ChevronRight, null, tint = Muted)
                }
                if (goal.longest > 0) Hint("Longest run · ${units.distance(goal.longest)}")
                GoalProgress(goal, units)
            }
        }
        item { Heading("Recent runs") }
        if (state.runs.isEmpty()) item { EmptyHistory() }
        items(state.runs.take(5)) { run -> RunRow(run, units) { select(run) } }
        if (state.runs.size > 5) item { LinkRow(Icons.Rounded.History, "View all runs", action = allRuns) }
    }
}

@Composable
private fun OverviewPanel(data: Overview, period: Period, units: Units) {
    Panel {
        Text("Total distance", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        Text(units.distance(data.meters, showZero = data.count == 0), style = MaterialTheme.typography.headlineLarge,
            fontWeight = FontWeight.Bold, color = Lime)
        if (data.meters > 0) {
            val start = data.buckets.first().start
            val date = DateTimeFormatter.ofPattern(if (period == Period.MONTHS) "MMM yyyy" else "MMM d")
            val frequency = when (period) {
                Period.DAYS -> "Daily"
                Period.WEEKS -> "Weekly"
                Period.MONTHS -> "Monthly"
            }
            Hint("$frequency · ${start.format(date)} – ${LocalDate.now().format(date)}")
            DistanceBars(data.buckets, period, units)
        } else Hint(if (data.count == 0) "No runs in this period." else "No distance recorded in this period.")
        HorizontalDivider(color = Track)
        Stats(
            "Runs" to data.count.toString(),
            "Active time" to elapsedClock(data.seconds),
            "Avg pace /${units.name}" to units.pace(data.pace)
        )
        if (data.unmeasured in 1 until data.count) Hint("Pace uses only runs with distance.")
        if (data.hard.completed + data.easy.completed > 0) {
            HorizontalDivider(color = Track)
            Text("Pace by effort", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            EffortRow(Stage.HARD, data.hard, units)
            EffortRow(Stage.EASY, data.easy, units)
            if (data.hard.measured < data.hard.completed || data.easy.measured < data.easy.completed) {
                Hint("Only completed intervals with usable pace readings count toward pace.")
            }
        }
    }
}

@Composable
private fun EffortRow(stage: Stage, data: EffortSummary, units: Units) {
    if (data.completed == 0) return
    val pace = data.pace?.let { "${units.pace(it)} min/${units.name}" } ?: "No pace"
    val detail = "${data.measured} of ${data.completed} measured"
    Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        if (largeType) {
            Text(stage.title)
            Text(pace, color = stage.tint, fontWeight = FontWeight.Bold)
        } else Row(verticalAlignment = Alignment.CenterVertically) {
            Text(stage.title, Modifier.weight(1f))
            Text(pace, color = stage.tint, fontWeight = FontWeight.Bold)
        }
        Hint(detail)
    }
}

@Composable
private fun DistanceBars(buckets: List<Bucket>, period: Period, units: Units) {
    val peak = buckets.maxOf { it.meters }
    val shape = RoundedCornerShape(5.dp)
    val formatter = DateTimeFormatter.ofPattern(period.label)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(if (period == Period.MONTHS) 4.dp else 7.dp)) {
        buckets.forEach { bucket ->
            val label = when {
                bucket.count == 0 -> "No runs"
                bucket.meters == 0.0 -> "No distance recorded"
                else -> units.distance(bucket.meters)
            }
            Column(
                Modifier.weight(1f).clearAndSetSemantics { contentDescription = "${bucket.start} · $label" },
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                if (period == Period.WEEKS && !largeType) Text(units.distanceNumber(bucket.meters),
                    style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Box(Modifier.fillMaxWidth().height(70.dp).clip(shape).background(Track),
                    contentAlignment = Alignment.BottomCenter) {
                    if (bucket.meters > 0) Box(Modifier.fillMaxWidth()
                        .fillMaxHeight((bucket.meters / peak).toFloat().coerceAtLeast(0.03f)).clip(shape).background(Lime))
                }
                Text(bucket.start.format(formatter), style = MaterialTheme.typography.labelSmall, color = Muted)
            }
        }
    }
}

@Composable
private fun EmptyHistory() {
    Panel { Hint("Finish a workout to see your first run here.") }
}

@Composable
private fun RunRow(run: Run, units: Units, action: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(CardShape).background(CardBg)
            .clickable(role = Role.Button, onClick = action).padding(16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(run.workout.name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Hint(runDate(run.started))
            val distance = if (run.totalMeters > 0) " · ${units.distance(run.totalMeters)}" else ""
            val status = if (run.finishedAsPlanned) "" else " · Partial"
            Hint("${elapsedClock(run.activeSeconds)}$distance$status", Color.White)
        }
        Icon(Icons.Rounded.ChevronRight, null, tint = Muted)
    }
}

@Composable
internal fun RunList(
    history: List<Run>, units: Units, position: LazyListState, filter: String?, setFilter: (String?) -> Unit,
    back: () -> Unit, select: (Run) -> Unit
) {
    val workouts = remember(history) { history.map { it.workout }.distinctBy { it.id } }
    val active = workouts.find { it.id == filter }
    val matches = remember(history, active) { if (active == null) history else history.filter { it.workout.id == active.id } }
    val scope = rememberCoroutineScope()
    fun choose(id: String?) {
        setFilter(id)
        scope.launch { position.scrollToItem(0) }
    }
    Column {
        TopLine("All runs", back)
        LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            item { FilterChip(active == null, { choose(null) }, label = { Text("All") }) }
            items(workouts) { workout ->
                FilterChip(workout == active, { choose(workout.id) }, label = { Text(workout.name) })
            }
        }
        LazyColumn(
            Modifier.weight(1f), state = position, contentPadding = ScreenInset,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (active != null) item { ProgressPanel(active, progress(active, history), units) }
            if (history.isEmpty()) item { EmptyHistory() }
            items(matches) { run -> RunRow(run, units) { select(run) } }
        }
    }
}

@Composable
internal fun ProgressPanel(workout: Workout, points: List<PacePoint>, units: Units) {
    val hard = workout.steps.any { it.stage == Stage.HARD }
    Panel {
        Heading(if (hard) "Hard pace trend" else "Pace trend")
        val label = progressSummary(points, units)
        if (label == null) {
            Hint("Complete this workout with distance readings to set a baseline.")
        } else {
            Text(label, color = Lime, fontWeight = FontWeight.Bold)
            if (points.size > 1) {
                val first = points.first()
                val last = points.last()
                PacePlot(points.map { it.pace to Stage.HARD }, units)
                Stats(
                    runDate(first.run.started, "MMM d, yyyy") to "${units.pace(first.pace)}/${units.name}",
                    runDate(last.run.started, "MMM d, yyyy") to "${units.pace(last.pace)}/${units.name}"
                )
            } else Hint("Repeat this setup to compare your pace.")
            Hint(if (workout.open) "Open workouts can vary in length."
                else "Only completed runs with the same intervals and targets count.")
        }
    }
}
