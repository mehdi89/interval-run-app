package com.mehdi89.intervalrun

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt

@Composable
internal fun RunReport(coach: Coach, run: Run, units: Units, done: () -> Unit) {
    val history = coach.state.runs
    val matches = remember(run) { matchingEfforts(run.splits) }
    val mixed = remember(run) { mixedHardEndpoints(run.splits) }
    val points = remember(history, run) { progress(run.workout, history.filter { it.started <= run.started }) }
    val stages = remember(run) { Stage.entries.filter { stage -> run.splits.any { it.step.stage == stage } } }
    var filter by rememberSaveable(run.id) { mutableIntStateOf(0) }
    var selected by rememberSaveable(run.id) { mutableIntStateOf(0) }
    var deleting by rememberSaveable { mutableStateOf(false) }
    val visible = remember(run, filter) {
        run.splits.indices.filter { filter == 0 || run.splits[it].step.stage == stages[filter - 1] }
    }
    val timeline = remember(run) { run.splits.runningFold(0.0) { time, split -> time + split.seconds } }
    val interval = visible[selected]
    val split = run.splits[interval]
    val trace = remember(run, interval) {
        run.samples.filter { it.seconds > timeline[interval] && it.seconds <= timeline[interval + 1] }
    }
    val pacePoints = remember(run, visible) {
        visible.map { index -> run.splits[index].let { it.measuredPace to it.step.stage } }
    }
    val maxDuration = remember(run) { run.splits.maxOf { it.seconds }.coerceAtLeast(1.0) }
    Column {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(Modifier.weight(1f)) {
                Text(run.workout.name, style = MaterialTheme.typography.titleMedium, maxLines = 2)
                Hint(runDate(run.started))
            }
            RoundIcon(Icons.Rounded.DeleteOutline, "Delete run", Danger) { deleting = true }
        }
        LazyColumn(
            Modifier.weight(1f), contentPadding = ScreenInset,
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Heading(if (run.finishedAsPlanned) "Run complete" else "Run saved", big = true, modifier = Modifier.weight(1f))
                    Icon(Icons.Rounded.Check, null, Modifier.size(48.dp).clip(CircleShape).background(Complete).padding(8.dp), tint = Ink)
                }
                if (!run.finishedAsPlanned) Hint("Partial or skipped intervals are listed below.")
            }
            if (mixed != null) item {
                Text("First to last hard effort · ${units.change(mixed.first, mixed.second)}",
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Hint("${units.pace(mixed.first)} → ${units.pace(mixed.second)} min/${units.name} · Effort lengths or targets may differ.")
            } else if (matches.isNotEmpty()) item {
                val pair = matches.first()
                Text("${units.repeatTarget(pair.step)} hard repeats · ${units.change(pair.first, pair.last)}",
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Hint("First ${units.pace(pair.first)} → last ${units.pace(pair.last)} min/${units.name}")
            }
            item { PaceTiles(run, units, stages) }
            item {
                Stats(
                    "Distance" to units.distance(run.totalMeters),
                    "Active time" to elapsedClock(run.activeSeconds),
                    "Avg pace /${units.name}" to units.pace(measuredPace(run.activeSeconds, run.totalMeters))
                )
            }
            item {
                Panel {
                    Heading("Pace progression")
                    if (stages.size > 1) Choices(listOf("All") + stages.map { it.shortName }, filter) {
                        filter = it
                        selected = 0
                    }
                    if (pacePoints.any { it.first != null }) {
                        PacePlot(pacePoints, units, selected) { selected = it }
                        Hint("Faster is higher · Tap the chart or use the arrows.")
                    } else Hint("No pace recorded. Time and interval details are available below.")
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton({ selected-- }, enabled = selected > 0) {
                            Icon(Icons.Rounded.ChevronLeft, "Previous interval")
                        }
                        Column(Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                            horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("${interval + 1} · ${split.step.stage.title}", color = split.step.stage.tint, fontWeight = FontWeight.Bold)
                            Text("${clock(split.seconds.roundToInt())} · ${units.distance(split.meters)}")
                            if (split.measuredPace != null) {
                                Text("${units.pace(split.measuredPace)} min/${units.name}", fontWeight = FontWeight.Bold)
                            }
                            if (!split.completed) Hint("Partial")
                        }
                        IconButton({ selected++ }, enabled = selected < visible.lastIndex) {
                            Icon(Icons.Rounded.ChevronRight, "Next interval")
                        }
                    }
                    if (trace.any { it.pace != null }) {
                        HorizontalDivider(color = Track)
                        Hint("Inside interval ${interval + 1} · GPS pace")
                        Trace(trace, split.step.stage.tint)
                        val readings = trace.mapNotNull { it.pace }
                        Hint("${units.pace(readings.min())} – ${units.pace(readings.max())} min/${units.name}")
                    }
                }
            }
            item { ProgressPanel(run.workout, points, units) }
            if (matches.size > 1 || mixed != null && matches.isNotEmpty()) item {
                Panel {
                    Heading("Matching hard efforts")
                    Hint("First and last completed repeat for each target")
                    matches.forEach { (step, first, last) ->
                        Text("${units.repeatTarget(step)} · ${units.change(first, last)}", color = Lime, fontWeight = FontWeight.Bold)
                        Hint("${units.pace(first)} → ${units.pace(last)} min/${units.name}")
                    }
                }
            }
            item {
                Heading(if (filter == 0) "All intervals" else "${stages[filter - 1].shortName} intervals")
                Hint("Bar length shows active time.")
            }
            itemsIndexed(visible) { i, index ->
                val lap = run.splits[index]
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp))
                    .background(if (i == selected) CardBg else Ink)
                    .clickable(role = Role.Button) { selected = i }.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("${index + 1} · ${lap.step.stage.title}${if (!lap.completed) " · Partial" else ""}",
                        color = lap.step.stage.tint, fontWeight = FontWeight.Bold)
                    Box(Modifier.fillMaxWidth().height(6.dp).clip(CircleShape).background(Track)) {
                        Box(Modifier.fillMaxWidth((lap.seconds / maxDuration).toFloat()).fillMaxHeight()
                            .clip(CircleShape).background(lap.step.stage.tint))
                    }
                    Stats(
                        "Time" to clock(lap.seconds.roundToInt()),
                        "Distance" to units.distance(lap.meters),
                        "Pace /${units.name}" to units.pace(lap.measuredPace)
                    )
                }
            }
        }
        BottomAction("Done", action = done)
    }
    if (deleting) ConfirmDelete("Delete run?", "This permanently removes the run and its measurements from this device.",
        { deleting = false }) {
        coach.deleteRun(run.id)
        coach.select(null)
    }
}

@Composable
private fun PaceTiles(run: Run, units: Units, stages: List<Stage>) {
    val groups = stages.filter { it == Stage.HARD || it == Stage.EASY || it == Stage.WALK }.ifEmpty { stages }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        groups.chunked(if (largeType) 1 else 2).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { stage ->
                    val efforts = run.splits.filter { it.completed && it.step.stage == stage }
                    val pace = weightedPace(efforts)
                    Column(
                        Modifier.weight(1f).clip(CardShape).background(stage.tint).padding(14.dp)
                            .semantics(mergeDescendants = true) {},
                        verticalArrangement = Arrangement.spacedBy(3.dp)
                    ) {
                        Text("${stage.title.uppercase()} PACE", style = MaterialTheme.typography.labelMedium, color = Ink)
                        Text(units.pace(pace), style = MaterialTheme.typography.headlineLarge, color = Ink, fontWeight = FontWeight.Bold)
                        Text("min/${units.name}", color = Ink, fontWeight = FontWeight.Bold)
                        Text("${efforts.size} complete", color = Ink, style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }
        if (run.splits.any { it.meters <= 0 || !it.completed }) Hint("Pace tiles use completed intervals. A dash means a reading is missing.")
    }
}

@Composable
internal fun PacePlot(
    points: List<Pair<Double?, Stage>>, units: Units, active: Int? = null, select: ((Int) -> Unit)? = null
) {
    val values = points.mapNotNull { it.first }
    if (values.isEmpty()) return
    val low = values.min()
    val high = values.max()
    val span = (high - low).coerceAtLeast(1.0)
    val last = points.lastIndex
    val detail = "${values.size} paces, fastest ${units.pace(low)}, slowest ${units.pace(high)} per ${units.name}"
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.height(136.dp), verticalArrangement = Arrangement.SpaceBetween) {
            Text(units.pace(low), color = Muted, style = MaterialTheme.typography.labelSmall)
            Text("min/${units.name}", color = Muted, style = MaterialTheme.typography.labelSmall)
            Text(units.pace(high), color = Muted, style = MaterialTheme.typography.labelSmall)
        }
        val click = if (select == null) Modifier else Modifier.pointerInput(last) {
            detectTapGestures { position ->
                val margin = 8.dp.toPx()
                val fraction = (position.x - margin) / (size.width - 2 * margin).coerceAtLeast(1f)
                select((fraction * last).roundToInt().coerceIn(0, last))
            }
        }
        Canvas(Modifier.weight(1f).height(136.dp).semantics { contentDescription = detail }.then(click)) {
            val margin = 8.dp.toPx()
            val width = size.width - 2 * margin
            val height = size.height - 2 * margin
            repeat(5) { n ->
                val y = margin + height * n / 4
                drawLine(Track, Offset(0f, y), Offset(size.width, y), 1.dp.toPx())
            }
            val previous = mutableMapOf<Stage, Offset>()
            points.forEachIndexed { index, (value, stage) ->
                val x = if (last == 0) center.x else margin + width * index / last
                if (index == active) drawLine(Muted, Offset(x, 0f), Offset(x, size.height), 1.dp.toPx())
                if (value == null) previous.remove(stage)
                else {
                    val y = if (low == high) center.y else margin + height * ((value - low) / span).toFloat()
                    val point = Offset(x, y)
                    previous[stage]?.let { drawLine(stage.tint, it, point, 2.dp.toPx()) }
                    drawCircle(stage.tint, (if (index == active) 6 else 3).dp.toPx(), point)
                    previous[stage] = point
                }
            }
        }
    }
}
