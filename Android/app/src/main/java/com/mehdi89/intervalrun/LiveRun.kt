package com.mehdi89.intervalrun

import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlin.math.ceil
import kotlin.math.roundToInt

@Composable
internal fun LiveRun(coach: Coach, live: Live, units: Units) {
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val sound = coach.state.sound
    val step = live.step
    val accent = step.stage.tint
    val title = if (live.paused) "Paused" else if (step.stage == Stage.HARD) "Run hard" else step.stage.title
    var finish by rememberSaveable { mutableStateOf(false) }
    var confirmDiscard by rememberSaveable { mutableStateOf(false) }
    val view = LocalView.current
    DisposableEffect(view, live.paused) {
        val previous = view.keepScreenOn
        view.keepScreenOn = !live.paused
        onDispose { view.keepScreenOn = previous }
    }
    BackHandler { finish = true }
    val remaining = when {
        step.seconds > 0 -> clock(ceil(step.seconds - live.stepSeconds).toInt().coerceAtLeast(0))
        step.meters > 0 -> units.target(ceil(step.meters - live.stepMeters).toInt().coerceAtLeast(0))
        else -> clock(live.stepSeconds.toInt())
    }
    Column {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically) {
            RoundIcon(Icons.Rounded.Close, "Finish run", Color.White) { finish = true }
            Text(live.workout.name, Modifier.weight(1f), textAlign = TextAlign.Center, maxLines = 2,
                overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
            RoundIcon(
                if (sound) Icons.AutoMirrored.Rounded.VolumeUp else Icons.AutoMirrored.Rounded.VolumeOff,
                if (sound) "Mute cues" else "Enable cues", Color.White
            ) { coach.setSound(!sound) }
        }
        LazyColumn(Modifier.weight(1f), state = list, contentPadding = ScreenInset,
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            item {
                Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    val steps = live.workout.steps
                    val next = steps.getOrNull(live.index + 1) ?: steps.first().takeIf { live.workout.open }
                    if (steps.size in 2..40) Row(
                        Modifier.fillMaxWidth(0.8f), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        steps.forEachIndexed { i, stage ->
                            Box(Modifier.weight(1f).height(5.dp).clip(CircleShape).background(
                                when {
                                    i == live.index -> accent
                                    i < live.index -> if (live.splits.getOrNull(live.splits.size - live.index + i)?.completed == true)
                                        stage.stage.tint.copy(alpha = 0.6f) else Track
                                    else -> Track
                                }
                            ))
                        }
                    }
                    val label = if (live.workout.open) "INTERVAL ${live.splits.size + 1}"
                        else "INTERVAL ${live.index + 1} / ${steps.size}"
                    Text(label, style = MaterialTheme.typography.labelMedium, letterSpacing = 1.sp, color = Muted)
                    Text(title, style = MaterialTheme.typography.headlineMedium, color = accent, fontWeight = FontWeight.Bold,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                    Stadium(live, remaining)
                    Text(
                        when {
                            live.paused -> "${step.stage.title} · ${units.trigger(step)}"
                            next == null -> "Last interval"
                            else -> "Next  ·  ${next.stage.title}   ${units.trigger(next)}"
                        }, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center
                    )
                }
                Spacer(Modifier.height(18.dp))
                HorizontalDivider(color = Track)
                LivePace(live, units)
                HorizontalDivider(color = Track)
                Spacer(Modifier.height(12.dp))
                Stats(
                    "Distance · ${units.name}" to (if (live.meters > 0) units.distanceNumber(live.meters) else "—"),
                    "Elapsed" to elapsedClock(live.elapsed),
                    "Avg /${units.name}" to units.pace(measuredPace(live.elapsed, live.meters))
                )
                Spacer(Modifier.height(12.dp))
                HorizontalDivider(color = Track)
            }
            item { PaceComparison(live, units) }
            item { EffortTimes(live) }
            if (live.splits.isNotEmpty()) item {
                Panel {
                    Heading("Recent intervals")
                    live.splits.takeLast(5).forEach { split ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(split.step.stage.title, Modifier.weight(1f), color = split.step.stage.tint)
                            Text(if (!split.completed) "Skipped" else clock(split.seconds.roundToInt()))
                            Text("   ${units.pace(split.measuredPace)}/${units.name}")
                        }
                    }
                }
            }
        }
        Column(Modifier.padding(horizontal = 18.dp).padding(bottom = 10.dp)) {
            val below by remember(list) {
                derivedStateOf { list.firstVisibleItemIndex > 0 || list.firstVisibleItemScrollOffset > 0 }
            }
            TextButton(
                onClick = { scope.launch { list.scrollToItem(if (below) 0 else 1) } },
                modifier = Modifier.fillMaxWidth()
            ) {
                Icon(if (below) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown, null, tint = accent)
                Text(if (below) "$title · $remaining" else "Live charts", color = accent)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                ActionButton(
                    if (live.paused) "Resume" else "Pause", Modifier.weight(1f),
                    if (live.paused) Icons.Rounded.PlayArrow else Icons.Rounded.Pause,
                    accent, action = coach::pause
                )
                if (live.paused) ActionButton("Finish", Modifier.weight(1f), Icons.Rounded.Stop, CardBg) { finish = true }
                else ActionButton(if (step.manual || step.meters > 0) "Next" else "Skip", Modifier.weight(1f),
                    Icons.Rounded.SkipNext, CardBg, action = coach::next)
            }
        }
    }
    if (finish) AlertDialog(
        onDismissRequest = { finish = false }, title = { Text("Finish run?") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("Save ${elapsedClock(live.elapsed)} of active time to History.")
                TextButton({ finish = false; confirmDiscard = true }) { Text("Discard run", color = Danger) }
            }
        },
        dismissButton = { TextButton({ finish = false }) { Text("Go back") } },
        confirmButton = { TextButton({ finish = false; coach.finish() }) { Text("Finish & save") } }
    )
    if (confirmDiscard) AlertDialog(
        onDismissRequest = { confirmDiscard = false },
        title = { Text("Discard this run?") }, text = { Text("Your intervals and measurements will be lost.") },
        dismissButton = { TextButton({ confirmDiscard = false }) { Text("Keep run") } },
        confirmButton = { TextButton({ confirmDiscard = false; coach.discard() }) { Text("Discard", color = Danger) } }
    )
}

@Composable
private fun Stadium(live: Live, label: String) {
    val step = live.step
    val fraction = when {
        step.seconds > 0 -> 1 - live.stepSeconds / step.seconds
        step.meters > 0 -> 1 - live.stepMeters / step.meters
        else -> 1.0
    }.coerceIn(0.0, 1.0).toFloat()
    val accent = step.stage.tint
    BoxWithConstraints(
        Modifier.widthIn(max = 390.dp).fillMaxWidth().aspectRatio(1.82f)
            .clearAndSetSemantics {
                contentDescription = if (step.manual) "$label elapsed in this interval" else "$label remaining"
            }, contentAlignment = Alignment.Center
    ) {
        Canvas(Modifier.matchParentSize()) {
            val stroke = 8.dp.toPx()
            val inset = stroke / 2
            val r = (size.height - stroke) / 2
            val right = size.width - inset
            val bottom = size.height - inset
            val outline = Path().apply {
                moveTo(center.x, inset)
                lineTo(right - r, inset)
                arcTo(right - 2 * r, inset, right, bottom, -90f, 180f, false)
                lineTo(inset + r, bottom)
                arcTo(inset, inset, inset + 2 * r, bottom, 90f, 180f, false)
                close()
            }
            val measure = PathMeasure(outline, false)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Track.toArgb()
                style = Paint.Style.STROKE
                strokeWidth = stroke
                strokeCap = Paint.Cap.ROUND
            }
            val canvas = drawContext.canvas.nativeCanvas
            canvas.drawPath(outline, paint)
            val portion = Path()
            measure.getSegment(0f, measure.length * fraction, portion, true)
            paint.color = accent.toArgb()
            canvas.drawPath(portion, paint)
            val p = FloatArray(2)
            val t = FloatArray(2)
            repeat(120) { i ->
                measure.getPosTan(i * measure.length / 120, p, t)
                val start = 8.dp.toPx()
                val end = (if (i % 5 == 0) 14 else 11).dp.toPx()
                drawLine(Color(0xFF666769), Offset(p[0] - t[1] * start, p[1] + t[0] * start),
                    Offset(p[0] - t[1] * end, p[1] + t[0] * end), 1.dp.toPx())
            }
        }
        val size = with(LocalDensity.current) {
            (maxWidth * minOf(0.285f, 1.24f / label.length)).toSp()
        }
        Text(label, fontSize = size, lineHeight = size, fontWeight = FontWeight.Bold, maxLines = 1)
    }
}

@Composable
private fun LivePace(live: Live, units: Units) {
    val start = live.elapsed - live.stepSeconds
    val samples = live.samples.takeLastWhile { it.seconds > maxOf(start, live.elapsed - 60) }
    val current = live.pace.takeIf { !live.paused && live.tracking && samples.isNotEmpty() }
    Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(Modifier.weight(0.43f)) {
            Text("LIVE PACE /${units.name.uppercase()}", style = MaterialTheme.typography.labelSmall, color = Muted)
            Text(units.pace(current), style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
        }
        Column(Modifier.weight(0.57f)) {
            val message = when {
                live.paused -> "Tracking paused"
                !live.gpsEnabled -> "Timer only"
                !live.tracking -> "No GPS fix"
                current == null -> "Waiting for pace"
                live.step.targetPace != null -> "Target ${units.pace(live.step.targetPace.toDouble())}/${units.name}"
                else -> "Recent pace"
            }
            Text(message, color = live.step.stage.tint, style = MaterialTheme.typography.labelMedium)
            if (samples.any { it.pace != null }) Trace(samples, live.step.stage.tint)
        }
    }
}

@Composable
internal fun Trace(samples: List<Sample>, color: Color, modifier: Modifier = Modifier) {
    val values = samples.mapNotNull { it.pace }
    if (values.isEmpty()) return
    val low = values.min()
    val high = values.max()
    val span = (samples.last().seconds - samples.first().seconds).coerceAtLeast(1.0)
    val description = "${values.size} pace readings"
    Canvas(modifier.fillMaxWidth().height(46.dp).semantics { contentDescription = description }) {
        val pad = 5.dp.toPx()
        var previous: Offset? = null
        samples.forEachIndexed { index, sample ->
            if (index > 0 && sample.seconds - samples[index - 1].seconds > GAP_MS / 1000.0) previous = null
            val point = sample.pace?.let {
                val x = (sample.seconds - samples.first().seconds) / span
                val y = if (low == high) 0.5 else (it - low) / (high - low)
                Offset(pad + x.toFloat() * (size.width - 2 * pad), pad + y.toFloat() * (size.height - 2 * pad))
            }
            if (point != null) {
                previous?.let { drawLine(color, it, point, 2.dp.toPx()) }
                drawCircle(color, if (index == samples.lastIndex) 3.dp.toPx() else 1.dp.toPx(), point)
            }
            previous = point
        }
    }
}

@Composable
private fun PaceComparison(live: Live, units: Units) {
    val step = live.step
    val current = live.pace.takeIf {
        !live.paused && live.tracking && live.samples.lastOrNull()?.let { it.seconds > live.elapsed - live.stepSeconds } == true
    }
    val avg = measuredPace(live.stepSeconds, live.stepMeters).plausiblePace()
        ?.takeIf { current != null && live.stepSeconds >= 5 && live.stepMeters >= 3 }
    val previous = previousPace(step, live.splits)
    val target = step.targetPace?.toDouble()
    val bars = listOfNotNull(
        current?.let { Triple("Now", it, step.stage.tint) },
        avg?.let { Triple("Interval avg", it, Color.White) },
        previous?.let { Triple("Last ${units.trigger(step)}", it, Muted) },
        target?.let { Triple("Target", it, Recovery) }
    )
    Panel {
        Heading("Pace · min/${units.name}")
        bars.forEach { (title, value, color) ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(title, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                if (!largeType) Box(Modifier.weight(1f)) {
                    Box(Modifier.fillMaxWidth((bars.minOf { it.second } / value).toFloat()).height(9.dp)
                        .clip(CircleShape).background(color))
                }
                Text(units.pace(value), fontWeight = FontWeight.Bold)
            }
        }
        when {
            current != null && target != null -> Hint("${units.change(target, current)} vs target", step.stage.tint)
            avg != null && previous != null -> Hint("Avg · ${units.change(previous, avg)} vs last ${units.trigger(step)}", step.stage.tint)
            current == null -> Hint("No current pace reading")
            else -> Hint("Longer bars mean faster running.")
        }
    }
}

@Composable
private fun EffortTimes(live: Live) {
    val totals = Stage.entries.associateWith { stage ->
        live.splits.filter { it.step.stage == stage }.sumOf { it.seconds } +
            if (live.step.stage == stage) live.stepSeconds else 0.0
    }.filterValues { it > 0 }
    Panel {
        Heading("Time by effort")
        Row(Modifier.fillMaxWidth().height(15.dp).clip(CircleShape)) {
            totals.forEach { (stage, value) ->
                Box(Modifier.weight(value.toFloat()).fillMaxHeight().background(stage.tint))
            }
        }
        totals.forEach { (stage, value) ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(10.dp).clip(CircleShape).background(stage.tint))
                Text("  ${stage.title}", Modifier.weight(1f))
                Text(clock(value.roundToInt()), fontWeight = FontWeight.Bold)
            }
        }
    }
}
