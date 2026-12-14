package com.mehdi89.intervalrun

import android.app.Application
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.concurrent.Executors

/**
 * The activity and the foreground service share one recorder, confined to the
 * main thread. Storage operations run in order off the UI and sensor thread.
 */
internal class Session(
    private val application: Application,
    private val store: LibraryStore?,
    initialState: RunState = RunState(),
    private var engine: Engine? = null,
    val initialHistory: Boolean = false,
) {
    companion object {
        private var shared: Session? = null

        fun get(application: Application): Session = shared ?: Session(
            application, LibraryStore(application.noBackupFilesDir),
        ).also { shared = it }
    }

    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var savedAt = 0L
    private var storageUnavailable = false
    private var writeFailed = false
    var pendingStart: Workout? = null
    var state by mutableStateOf(initialState.copy(live = engine?.live()))
        private set
    var ready by mutableStateOf(store == null)
        private set
    var observer: ((Live?, Boolean) -> Unit)? = null

    init {
        val source = store
        if (source != null) io.execute {
            val library = runCatching { source.load() }
            val restored = library.getOrDefault(RunState())
            val checkpoint = runCatching {
                source.loadCheckpoint(restored)?.let { Engine(it, SystemClock.elapsedRealtime()) }
            }
            main.post {
                storageUnavailable = library.isFailure || checkpoint.isFailure
                engine = checkpoint.getOrNull()
                state = restored.copy(
                    live = engine?.live(),
                    notice = when {
                        storageUnavailable -> "Couldn’t open local data. Changes are disabled to protect existing files."
                        engine != null -> "Your last run was interrupted. Resume from the saved time or finish it here."
                        else -> null
                    },
                )
                ready = true
            }
        }
    }

    fun notice(message: String?) {
        state = state.copy(notice = message)
    }

    fun select(run: Run?) {
        state = state.copy(selected = run)
    }

    fun canChange(): Boolean {
        if (storageUnavailable) notice("Couldn’t open local data. No changes were saved.")
        return ready && !storageUnavailable
    }

    fun save(updated: RunState) {
        if (!canChange()) return
        state = updated
        persist { save(updated) }
    }

    fun start(workout: Workout, gpsEnabled: Boolean) {
        if (!workout.valid || engine != null || !canChange()) return
        val now = SystemClock.elapsedRealtime()
        engine = Engine(workout, System.currentTimeMillis(), now, gpsEnabled)
        state = state.copy(selected = null, notice = null)
        publish(now, force = true)
        startService()
    }

    private fun startService() {
        if (store == null || observer != null) return
        try {
            application.startForegroundService(Intent(application, RunService::class.java))
        } catch (_: RuntimeException) {
            serviceLost()
        }
    }

    fun serviceLost() {
        if (state.live?.paused == false) {
            update(force = true) { togglePause(it) }
            notice("Recording stopped. Your run is paused. Resume with Interval Run open.")
        }
    }

    fun pause() {
        if (!canChange()) return
        update(force = true) { togglePause(it) }
        if (state.live?.paused == false) startService()
    }

    fun next() = update(force = true) { next(it) }
    fun finish() = update(force = true) { finish(it) }
    fun tick(reading: Reading? = null) = update { tick(it, reading) }
    fun loseSignal() = update { loseSignal() }

    fun discard() {
        if (engine == null || !canChange()) return
        engine = null
        state = state.copy(live = null, selected = null, notice = null)
        persist { checkpoint(null) }
        observer?.invoke(null, false)
    }

    private inline fun update(force: Boolean = false, action: Engine.(Long) -> Unit) {
        val active = engine ?: return
        if (!canChange()) return
        val now = SystemClock.elapsedRealtime()
        active.action(now)
        publish(now, force)
    }

    private fun publish(now: Long, force: Boolean) {
        val active = engine ?: return
        val before = state.live
        val live = active.live()
        if (live == null) {
            val run = active.result()
            engine = null
            val completed = state.copy(
                live = null,
                selected = run,
                runs = if (run == null) state.runs else (listOf(run) + state.runs).sortedByDescending { it.started },
                notice = if (run == null) "No active time was recorded." else null,
            )
            state = completed
            persist {
                save(completed)
                checkpoint(null)
            }
            observer?.invoke(null, run != null)
            return
        }
        state = state.copy(live = live)
        val changed = before?.splits?.size != live.splits.size || before.paused != live.paused
        if (force || changed || now - savedAt >= 5_000) {
            savedAt = now
            val snapshot = active.checkpoint()
            persist { checkpoint(snapshot) }
        }
        if (changed) observer?.invoke(live, false)
    }

    private fun persist(write: LibraryStore.() -> Unit) {
        val destination = store ?: return
        io.execute {
            try {
                destination.write()
                writeFailed = false
            } catch (_: Exception) {
                if (!writeFailed) main.post {
                    notice("Couldn’t save on this device. Your latest changes may be lost. Check available storage.")
                }
                writeFailed = true
            }
        }
    }
}
