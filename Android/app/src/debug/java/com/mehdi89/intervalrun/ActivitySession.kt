package com.mehdi89.intervalrun

import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import java.util.UUID
import kotlin.math.sin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Isolated, ephemeral sample workouts for screenshots. Never connects to storage or sensors. */
internal fun activitySession(activity: ComponentActivity): Session {
    val screen = activity.intent.getStringExtra("demo")
    if (screen !in setOf("live", "history", "report", "pyramid")) return Session.get(activity.application)
    val now = System.currentTimeMillis()
    val elapsed = SystemClock.elapsedRealtime()
    val plan = builtIns.first()
    val history = listOf(0, 2, 4, 7, 9, 11, 13, 15, 19, 22, 24, 26, 29).mapIndexed { index, days ->
        val pyramid = screen == "pyramid" && index == 0
        val workout = if (pyramid) builtIns[5] else when (index % 4) {
            1 -> builtIns[5]
            3 -> builtIns[2]
            else -> plan
        }
        val length = workout.steps.sumOf { it.seconds }
        val start = now - days * 86_400_000L - 3_600_000L
        val engine = Engine(workout, start, 0)
        for (second in 1..length) {
            val reading = if (pyramid) {
                val pace = pyramidPaces[checkNotNull(engine.live()).index] + 6 * sin(second / 7.0)
                Reading(1000.0 / pace, pace)
            } else sample(engine, second, index)
            engine.tick(second * 1000L, reading)
        }
        checkNotNull(engine.result())
    }
    val active = if (screen == "live") {
        val offset = 945
        val start = elapsed - offset * 1000L
        val engine = Engine(plan, now - offset * 1000L, start)
        for (second in 1..offset) engine.tick(start + second * 1000L, sample(engine, second, 0))
        engine
    } else null
    val custom = Workout(
        UUID.randomUUID().toString(), "Saturday strides", listOf(Step(Stage.WARMUP, 300)) +
            List(8) { if (it % 2 == 0) Step(Stage.HARD, 30) else Step(Stage.EASY, 90) } +
            Step(Stage.COOLDOWN, 300),
    )
    val initial = RunState(
        custom = listOf(custom), runs = history, goalMeters = 5000,
        selected = history.first().takeIf { screen == "report" || screen == "pyramid" },
    )
    val session = Session(activity.application, null, initial, active, screen != "live")
    activity.lifecycleScope.launch {
        while (true) {
            delay(1000)
            val live = session.state.live ?: continue
            if (!live.paused) session.tick(sample(live.step.stage, live.elapsed.toInt() + 1, 0))
        }
    }
    return session
}

private val pyramidPaces = listOf(335, 435, 321, 454, 348, 443, 329, 425, 311)

private fun sample(engine: Engine, second: Int, index: Int) =
    sample(checkNotNull(engine.live()).step.stage, second, index)

private fun sample(stage: Stage, second: Int, index: Int): Reading {
    val base = if (stage == Stage.HARD) 275.0 + index * 2.4 else 395.0 + index * 2.8
    val pace = base + 8 * sin(second / 11.0) + 4 * sin(second / 3.2) + 2 * sin(second / 1.7)
    return Reading(1000.0 / pace, pace)
}
