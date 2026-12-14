package com.mehdi89.intervalrun

import android.Manifest
import android.app.AlertDialog
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.lifecycle.lifecycleScope
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private lateinit var session: Session

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.BLACK),
        )
        session = activitySession(this)
        val coach = Coach(this, session)
        setContent {
            if (session.ready) IntervalApp(coach)
        }
    }

    override fun onDestroy() {
        // Keep an in-flight permission request across rotation, never across a closed activity.
        if (isFinishing) session.pendingStart = null
        super.onDestroy()
    }
}

class Coach internal constructor(
    private val activity: ComponentActivity,
    private val session: Session,
) {
    val state: RunState get() = session.state
    val initialHistory: Boolean get() = session.initialHistory

    private val permissions = activity.registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        val workout = session.pendingStart
        session.pendingStart = null
        if (workout != null) begin(workout)
    }
    private val createFile = activity.registerForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri -> if (uri != null) exportTo(uri) }
    private val openFile = activity.registerForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri -> if (uri != null) importFrom(uri) }

    fun start(workout: Workout) {
        if (!session.canChange() || state.live != null || session.pendingStart != null) return
        if (!workout.valid) return session.notice("Check the workout name and interval lengths.")
        val needed = buildList {
            if (!activity.preciseLocation()) {
                add(Manifest.permission.ACCESS_COARSE_LOCATION)
                add(Manifest.permission.ACCESS_FINE_LOCATION)
            }
            if (Build.VERSION.SDK_INT >= 33 &&
                activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (needed.isEmpty()) {
            begin(workout)
        } else {
            session.pendingStart = workout
            permissions.launch(needed.toTypedArray())
        }
    }

    private fun begin(workout: Workout) {
        val gps = activity.preciseLocation() && runCatching {
            activity.getSystemService(LocationManager::class.java).isProviderEnabled(LocationManager.GPS_PROVIDER)
        }.getOrDefault(false)
        if (gps) {
            session.start(workout, gpsEnabled = true)
        } else {
            val distance = if (workout.steps.any { it.meters > 0 }) {
                " Tap Next to leave each distance interval."
            } else ""
            confirm("Run without GPS?", "The timer and cues work without precise location. " +
                "Pace and distance need GPS.$distance", "Start timer") {
                session.start(workout, gpsEnabled = false)
            }
        }
    }

    fun pause() = session.pause()
    fun next() = session.next()
    fun finish() = session.finish()
    fun discard() = session.discard()
    fun select(run: Run?) = session.select(run)
    fun dismissNotice() = session.notice(null)
    fun setMiles(value: Boolean) = session.save(state.copy(miles = value))
    fun setSound(value: Boolean) = session.save(state.copy(sound = value))

    fun setGoal(meters: Int) {
        if (meters in 0..500_000) session.save(state.copy(goalMeters = meters))
        else session.notice("Choose a distance up to 500 km.")
    }

    fun save(workout: Workout) {
        val validId = runCatching { UUID.fromString(workout.id).toString().equals(workout.id, true) }.getOrDefault(false)
        if (!validId || !workout.valid || state.presets.any { it.id.equals(workout.id, true) }) {
            return session.notice("Use a new workout with a name and valid interval lengths.")
        }
        session.save(state.copy(custom = listOf(workout) + state.custom.filterNot { it.id == workout.id }))
    }

    fun deleteWorkout(id: String) = session.save(state.copy(custom = state.custom.filterNot { it.id == id }))

    fun deleteRun(id: String) {
        session.save(state.copy(
            runs = state.runs.filterNot { it.id == id }, selected = state.selected?.takeUnless { it.id == id },
        ))
    }

    fun exportData() {
        confirm(
            "Export private data?",
            "This unencrypted JSON file contains workout names, dates, splits, pace history, goals and preferences. " +
                "Anyone with the file can read it. Save it somewhere private.",
            "Choose file",
        ) {
            runCatching { createFile.launch("interval-run-library.json") }
                .onFailure { session.notice("No document provider is available to save the file.") }
        }
    }

    fun importData() {
        if (!session.canChange()) return
        runCatching { openFile.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) }
            .onFailure { session.notice("No document provider is available to open the file.") }
    }

    fun shareWorkout(workout: Workout) {
        document("Couldn’t share this workout. Try a smaller workout or save it again.", {
            val folder = File(activity.cacheDir, "workouts")
            folder.mkdirs()
            folder.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86_400_000 }
                ?.forEach { it.delete() }
            val file = File.createTempFile("workout-", ".json", folder)
            file.writeBytes(Transfer.share(workout))
            FileProvider.getUriForFile(activity, activity.packageName + ".workouts", file)
        }) { uri ->
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri("Workout", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(send, "Share workout"))
        }
    }

    private fun exportTo(uri: Uri) {
        val snapshot = state
        document("Couldn’t export this library. Check storage and the 16 MB file limit.", {
            require(uri.scheme == "content")
            requireNotNull(activity.contentResolver.openOutputStream(uri, "wt")).use { Transfer.export(snapshot, it) }
        }) { session.notice("Library exported.") }
    }

    private fun importFrom(uri: Uri) {
        val snapshot = state
        document("This isn’t a supported Android library or training file. Check the JSON and size. Nothing was changed.", {
            require(uri.scheme == "content")
            requireNotNull(activity.contentResolver.openInputStream(uri)).use { Transfer.preview(it, snapshot) }
        }) { preview ->
            confirm("Import into Interval Run?", preview.details, "Import") {
                if (snapshot != state || state.live != null) {
                    session.notice("Your library changed. Open the file again to review the latest changes.")
                } else {
                    session.save(preview.state.copy(notice = "Import complete."))
                }
            }
        }
    }

    private fun <T> document(error: String, work: () -> T, done: (T) -> Unit) {
        activity.lifecycleScope.launch {
            try {
                val result = withContext(Dispatchers.IO) { work() }
                if (!activity.isFinishing) done(result)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                session.notice(error)
            }
        }
    }

    private fun confirm(title: String, message: String, action: String, accepted: () -> Unit) {
        AlertDialog.Builder(activity)
            .setTitle(title)
            .setMessage(message)
            .setPositiveButton(action) { _, _ -> accepted() }
            .setNegativeButton("Cancel", null)
            .show()
    }
}
