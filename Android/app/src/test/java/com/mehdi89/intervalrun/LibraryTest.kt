package com.mehdi89.intervalrun

import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LibraryTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun unreadableLibraryDoesNotTrapRunnerInAnUnusableLiveScreen() {
        val store = LibraryStore(folder.root)
        val saved = Engine(builtIns.first(), 100, 0).checkpoint()
        store.checkpoint(saved)
        val library = File(folder.root, "library.json")
        library.writeText("broken")
        val failed = store.recover(3000)
        assertTrue(failed.readOnly)
        assertNull(failed.engine)
        assertEquals("broken", library.readText())
        assertEquals(saved, store.loadCheckpoint(RunState()))
        store.save(RunState(miles = true))
        val restored = store.recover(4000)
        assertFalse(restored.readOnly)
        assertTrue(restored.library.miles)
        assertTrue(checkNotNull(restored.engine).paused)
        File(folder.root, "active.json").writeText("broken")
        val badTimer = store.recover(5000)
        assertTrue(badTimer.readOnly)
        assertTrue(badTimer.library.miles)
        assertNull(badTimer.engine)
    }

    @Test fun timerOnlyChoiceSurvivesRestartEvenIfGpsBecomesAvailable() {
        val store = LibraryStore(folder.root)
        for (enabled in listOf(false, true)) {
            val engine = Engine(builtIns.first(), 100, 0, gpsEnabled = enabled)
            engine.tick(1000, Reading(3.0, 333.0))
            store.checkpoint(engine.checkpoint())
            val restored = Engine(checkNotNull(store.loadCheckpoint(RunState())), 2500)
            restored.togglePause(3000)
            restored.tick(4000, Reading(3.0, 333.0))
            val live = checkNotNull(restored.live())
            assertEquals(enabled, live.gpsEnabled)
            assertEquals(enabled, live.tracking)
            assertEquals(if (enabled) 6.0 else 0.0, live.meters, 0.0)
            assertEquals(2.0, live.elapsed, 0.0)
            assertEquals(enabled, live.samples.isNotEmpty())
        }
    }

    private val custom = Workout(
        UUID.randomUUID().toString(), "Hill strides 🏃",
        listOf(Step(Stage.HARD, 10, targetPace = 310), Step(Stage.WALK), Step(Stage.EASY, meters = 20)),
    )

    private fun run(): Run {
        val engine = Engine(custom, 1_720_000_000_000, 0)
        engine.tick(10_000, Reading(30.0, 330.0))
        engine.next(20_000)
        engine.tick(30_000, Reading(20.0, 500.0))
        return checkNotNull(engine.result())
    }

    private fun state() = RunState(
        custom = listOf(custom), runs = listOf(run()), miles = true, sound = false, goalMeters = 8047,
    )

    @Test fun freshDeviceAndLocalRoundTripPreserveSettingsAndCustomWorkouts() {
        val store = LibraryStore(folder.root)
        assertEquals(RunState(), store.load())
        val original = state()
        store.save(original.copy(selected = original.runs.single(), notice = "temporary"))
        assertEquals(original, LibraryStore(folder.root).load())
        assertFalse(File(folder.root, "library.json.tmp").exists())
        val cleared = original.copy(custom = emptyList(), miles = false, sound = true, goalMeters = 0)
        store.save(cleared)
        assertEquals(cleared, store.load())
        assertEquals(custom, store.load().runs.single().workout)
    }

    @Test fun recoveryUsesTheLastActiveClockAndRequiresResumeAfterReboot() {
        val store = LibraryStore(folder.root)
        val engine = Engine(custom, 1234, 250_000)
        engine.tick(266_000, Reading(40.0, 400.0))
        store.checkpoint(engine.checkpoint())
        val rebooted = LibraryStore(folder.root)
        val restored = Engine(checkNotNull(rebooted.loadCheckpoint(rebooted.load())), now = 500)
        restored.tick(100_000, Reading(10_000.0, 200.0))
        val live = checkNotNull(restored.live())
        assertTrue(live.paused)
        assertEquals(1, live.index)
        assertEquals(16.0, live.elapsed, 0.0)
        assertEquals(40.0, live.meters, 0.0)
        assertNull(live.pace)
        assertNull(live.samples.last().pace)
        restored.togglePause(101_000)
        restored.finish(102_000)
        val result = checkNotNull(restored.result())
        assertEquals(1234L, result.started)
        assertEquals(17.0, result.splits.sumOf { it.seconds }, 0.0)
        assertEquals(40.0, result.splits.sumOf { it.meters }, 0.0)
        assertEquals(engine.checkpoint().id, result.id)
        rebooted.save(RunState(runs = listOf(result)))
        assertNull(rebooted.loadCheckpoint(rebooted.load()))
        rebooted.checkpoint(null)
        assertNull(rebooted.loadCheckpoint(RunState()))
    }

    @Test fun unreadableLibraryIsNotSilentlyReplaced() {
        val file = File(folder.root, "library.json").apply { writeText("{broken") }
        assertThrows(IllegalArgumentException::class.java) { LibraryStore(folder.root).load() }
        assertEquals("{broken", file.readText())
    }

    @Test fun privateBackupMergesOnceAndNeverStoresSelectionOrLiveSession() {
        val initial = state()
        val output = ByteArrayOutputStream()
        val live = Engine(builtIns.first(), 1, 2).live()
        Transfer.export(initial.copy(selected = initial.runs.first(), live = live), output)
        val data = output.toByteArray()
        val restored = Transfer.preview(data.inputStream(), RunState()).state
        assertEquals(initial, restored)
        assertEquals(initial, Transfer.preview(data.inputStream(), restored).state)
        val edited = restored.copy(custom = listOf(custom.copy(name = "My edits")))
        assertEquals(edited, Transfer.preview(data.inputStream(), edited).state)
        assertFalse(data.decodeToString().contains("Norwegian"))
    }

    @Test fun invalidOrOversizedPrivateBackupsAreRejected() {
        val original = Library(state())
        val run = original.runs.single()
        val invalid = listOf(
            original.copy(schema = "interval-run.android/v2"),
            original.copy(goalMeters = -1),
            original.copy(workouts = listOf(builtIns.first())),
            original.copy(runs = listOf(run, run)),
            original.copy(runs = listOf(run.copy(splits = run.splits.reversed()))),
            original.copy(runs = listOf(run.copy(samples = run.samples.reversed()))),
            original.copy(runs = listOf(run.copy(samples = listOf(Sample(1.0, -1.0, null))))),
            original.copy(runs = listOf(run.copy(samples = listOf(Sample(1000.0, 50.0, 400.0))))),
        )
        invalid.forEach {
            assertThrows(IllegalArgumentException::class.java) {
                Transfer.preview(Json.encodeToString(it).byteInputStream(), RunState())
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            Transfer.preview(ByteArray(16 * 1024 * 1024 + 1).inputStream(), RunState())
        }
    }

    @Test fun sharedTemplateContainsNoRunHistoryOrInternalIdentifier() {
        val bytes = Transfer.share(custom)
        val text = bytes.decodeToString()
        assertTrue(text.contains("interval-run.training/v1"))
        assertTrue(text.contains("\"paceSecondsPerKm\":310"))
        assertTrue(text.contains("\"manual\":true"))
        listOf(custom.id, "started", "samples", "miles", "sound", "latitude", "longitude").forEach {
            assertFalse(text.contains(it))
        }
        val preview = Transfer.preview(bytes.inputStream(), RunState())
        val imported = preview.state.custom.single()
        assertNotEquals(custom.id, imported.id)
        assertEquals(custom.copy(id = imported.id), imported)
        assertEquals(preview.state, Transfer.preview(bytes.inputStream(), preview.state).state)
        assertEquals(RunState(), Transfer.preview(Transfer.share(builtIns[4]).inputStream(), RunState()).state)
    }

    @Test fun trainingPlanImportsIntervalsWithoutSilentlyApplyingCalendarEntries() {
        val plan = """
          {"schema":"interval-run.training/v1","kind":"plan","title":"Saturday strides",
          "audience":"Club runners","equipment":"Timer",
          "workouts":[{"id":"strides","name":"Easy strides","warmupSec":300,"cooldownSec":300,
          "blocks":[{"repeat":4,"finalRecovery":true,
          "steps":[{"stage":"hard","seconds":30},{"stage":"easy","seconds":90}]}]}],
          "schedule":[{"week":1,"day":6,"workout":"strides"},{"week":2,"day":6,"workout":"strides"}]}
        """
        val preview = Transfer.preview(plan.byteInputStream(), RunState())
        val imported = preview.state.custom.single()
        assertEquals(1080, imported.steps.sumOf { it.seconds })
        assertEquals(Stage.WARMUP, imported.steps.first().stage)
        assertEquals(Stage.COOLDOWN, imported.steps.last().stage)
        assertTrue(preview.details.contains("schedule"))
        val omitted = Transfer.preview(plan.replace(":true", ":false").byteInputStream(), RunState())
        assertEquals(990, omitted.state.custom.single().steps.sumOf { it.seconds })
    }

    @Test fun goalImportRequiresPreviewAndLeavesOriginalUntouched() {
        val goal = """
          {"schema":"interval-run.training/v1","kind":"goal","title":"Build to 5K",
          "targetMetres":5000,"aim":"finish"}
        """
        val original = state()
        val updated = Transfer.preview(goal.byteInputStream(), original)
        assertEquals(original.copy(goalMeters = 5000), updated.state)
        assertEquals(8047, original.goalMeters)
    }

    @Test fun malformedInstructionsAreRejectedBeforeAnyMerge() {
        val original = Transfer.share(custom).decodeToString()
        listOf(
            original.replace("/v1", "/v2"),
            original.replace("\"seconds\":10", "\"seconds\":0"),
            original.replace("\"seconds\":10", "\"seconds\":10,\"manual\":true"),
            original.replace("\"seconds\":10", "\"seconds\":10,\"other\":1"),
            original.replace("\"seconds\":10", "\"metres\":0.5"),
            "[".repeat(50_000),
        ).forEach {
            assertThrows(IllegalArgumentException::class.java) {
                Transfer.preview(it.byteInputStream(), RunState())
            }
        }
    }
}
