import XCTest
import Foundation
import SwiftData
import RunCore
@testable import IntervalRun

@MainActor final class TrainingTests: XCTestCase {
    private func make(_ directory: URL? = nil, sync: MockSync = MockSync(), tracker: MockTracker = MockTracker()) -> Coach {
        Coach(tracker: tracker, audio: MockCues(), sync: sync, clock: MockClock(),
              storeDirectory: directory, useInMemoryStore: directory == nil)
    }

    private func run(_ plan: Plan, day: Date, meters: Double = 2500) -> Record {
        var engine = Engine(plan: plan)
        engine.update(elapsed: 1200, meters: meters)
        if !engine.finished { engine.finish() }
        return Record(id: UUID(), date: day, engine: engine, heart: [135], averageHeart: 135, energy: 87,
                      samples: [130,140], trace: RunTrace(pulses: [.init(elapsed: 3, bpm: 132)],
                                                         pauses: [.init(elapsed: 140, meters: 230, duration: 16)]))
    }

    func testEncryptedBackupAtomicRestoreDuplicatesRollbackAndReload() async throws {
        let first = make()
        let plan = Plan(name: "My easy effort", steps: [Step(stage: .easy, trigger: .time(1200))])
        var source = RunnerLibrary(first)
        let record = run(plan, day: .now.addingDays(-1))
        source.plans = [plan]
        source.runs = [record]
        source.training.checkins[record.id] = .comfortable
        source.training.schedule.goal = RunGoal()
        var edited = source.training.schedule
        edited.goal?.metres = 42195
        source.training.accept(edited, label: "New target")
        source.settings.miles = !source.settings.miles
        source.settings.tones = !source.settings.tones
        let password = UUID().uuidString
        let bytes = try BackupCodec.seal(source, password: password)
        XCTAssertNotEqual(try BackupCodec.seal(source, password: password), bytes)
        XCTAssertNil(bytes.range(of: Data(plan.name.utf8)))
        XCTAssertThrowsError(try BackupCodec.open(bytes, password: UUID().uuidString))
        var broken = bytes
        broken[broken.count - 1] ^= 1
        XCTAssertThrowsError(try BackupCodec.open(broken, password: password))
        let filename = try BackupCodec.saveLocal(bytes)
        let folder = URL.documentsDirectory.appending(path: "Interval Run backups", directoryHint: .isDirectory)
        let url = folder.appending(path: filename)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        guard case let .backup(contents) = try await InboxFile.read(url).content else { return XCTFail("Wrong file type") }
        let decoded = try BackupCodec.open(contents, password: password)
        XCTAssertEqual(decoded, source.portable)
        XCTAssertTrue(decoded.runs[0].trace.pulses.isEmpty)
        XCTAssertEqual(decoded.runs[0].engine, record.engine)
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sync = MockSync()
        let tracker = MockTracker()
        let target = make(dir, sync: sync, tracker: tracker)
        let before = RunnerLibrary(target)
        defer { before.settings.apply(to: target) }
        let merge = LibraryMerge(before, decoded)
        let result = merge.result(keepBoth: false, preferences: true, schedule: true)
        try target.commit(result, replacing: before)
        let after = RunnerLibrary(target)
        XCTAssertTrue(try XCTUnwrap(after.runs.first).imported)
        XCTAssertEqual(after.settings, source.settings)
        XCTAssertEqual(after.training.schedule, source.training.schedule)
        XCTAssertTrue(LibraryMerge(after, decoded).additions.isEmpty)
        let reloaded = make(dir)
        XCTAssertEqual(reloaded.history.count, 1)
        XCTAssertEqual(reloaded.training.undo?.goal?.metres, 10000)
        XCTAssertEqual(reloaded.training.log.last, "New target")
        XCTAssertEqual(tracker.finishCount, 0)
        XCTAssertTrue(sync.sentRecords.isEmpty)
        var ledger = StravaSync.Ledger()
        ledger.linked = true
        ledger.automaticSince = .distantPast
        XCTAssertFalse(ledger.shouldSend(after.runs[0]))
        XCTAssertThrowsError(try target.commit(result, replacing: before))
        try target.commit(before, replacing: after, undo: true)
        XCTAssertEqual(RunnerLibrary(target), before)
        XCTAssertTrue(make(dir).history.isEmpty)
    }

    func testUnreadableEntriesStayRecoverableWithoutBlockingUnrelatedSaves() throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = ModelConfiguration(url: dir.appendingPathComponent("runs.store"), cloudKitDatabase: .none)
        let old = Data("unreadable".utf8)
        do {
            let db = try ModelContainer(for: Entry.self, configurations: config)
            db.mainContext.insert(Entry("training", old))
            db.mainContext.insert(Entry("run.invalid", old))
            try db.mainContext.save()
        }
        let coach = make(dir)
        var state = TrainingState()
        state.schedule.goal = RunGoal()
        XCTAssertTrue(coach.saveTraining(state))
        XCTAssertTrue(coach.saveTraining(state))
        let db = try ModelContainer(for: Entry.self, configurations: config)
        let entries = try db.mainContext.fetch(FetchDescriptor<Entry>())
        XCTAssertEqual(entries.filter { $0.key.hasPrefix("recovery.training.") && $0.data == old }.count, 1)
        XCTAssertTrue(entries.contains { $0.key == "run.invalid" && $0.data == old })
        XCTAssertEqual(make(dir).training.schedule.goal, state.schedule.goal)
    }

    func testConflictingRunIDsKeepTheirOwnCheckinsAndScheduledCopiesCanBeBackedUp() throws {
        let coach = make()
        var plan = Plan(name: "Watch session", steps: [Step(stage: .easy, trigger: .time(1200))])
        plan.scheduledDay = Date().trainingDay
        coach.save(plan)
        XCTAssertNil(coach.saved.first?.scheduledDay)
        var first = RunnerLibrary(coach)
        var second = first
        let local = run(plan, day: .now.addingDays(-3))
        var other = run(plan, day: .now.addingDays(-1))
        other.id = local.id
        first.runs = [local]
        second.runs = [other]
        second.training.checkins[other.id] = .hard
        second.training.schedule.goal = RunGoal()
        second.training.schedule.goal?.baselineID = other.id
        try first.portable.validate()
        let merged = LibraryMerge(first, second.portable).result(keepBoth: false, preferences: false, schedule: true)
        XCTAssertEqual(merged.runs.count, 2)
        XCTAssertNil(merged.training.checkins[local.id])
        XCTAssertEqual(merged.training.checkins[merged.runs[0].id], .hard)
        XCTAssertEqual(merged.training.schedule.goal?.baselineID, merged.runs[0].id)
        XCTAssertTrue(LibraryMerge(merged, second.portable).additions.isEmpty)
        XCTAssertTrue(LibraryMerge(merged, second.portable, activitiesOnly: true).additions.isEmpty)
    }

    func testConflictsAndImportedWeekNeverReplacePresetOrScheduledRun() throws {
        let coach = make()
        var first = RunnerLibrary(coach)
        var original = Plan.presets[5]
        original.id = UUID()
        first.plans = [original]
        var foreign = first
        foreign.plans[0].warmup = 200
        let merge = LibraryMerge(first, foreign)
        XCTAssertEqual(merge.conflicts.count, 1)
        let kept = merge.result(keepBoth: true, preferences: false, schedule: false)
        XCTAssertEqual(kept.plans.count, 2)
        XCTAssertEqual(Set(kept.plans.map(\.id)).count, 2)
        XCTAssertTrue(LibraryMerge(kept, foreign).conflicts.isEmpty)
        let day = Date.now.addingDays(8)
        let file = TrainingFile(kind: .plan, title: "My schedule", workouts: [.init(Plan.presets[5], id: "a")],
                                schedule: [.init(week: 1, day: day.weekdayIndex, workout: "a"),
                                           .init(week: 2, day: day.weekdayIndex, workout: "a")])
        var state = TrainingState()
        var plans = [Plan]()
        try state.importTemplate(file, into: &plans, start: nil)
        XCTAssertEqual(plans.count, 1)
        XCTAssertTrue(state.schedule.sessions.isEmpty)
        XCTAssertNotEqual(plans.first?.id, Plan.presets[5].id)
        try state.importTemplate(file, into: &plans, start: day)
        XCTAssertEqual(state.schedule.sessions.count, 2)
        let scheduled = state.schedule.sessions
        XCTAssertNotEqual(scheduled[0].id, scheduled[1].id)
        XCTAssertEqual(scheduled[0].plan.comparisonID, plans[0].id)
        let firstRun = run(scheduled[0].plan, day: scheduled[0].day)
        let secondRun = run(scheduled[1].plan, day: scheduled[1].day)
        XCTAssertEqual(WorkoutProgress(plan: plans[0], history: [firstRun, secondRun])?.runs.count, 2)
        XCTAssertNil(scheduled[1].record(in: [firstRun]))
        let snapshot = state
        XCTAssertThrowsError(try state.importTemplate(file, into: &plans, start: day))
        XCTAssertEqual(state, snapshot)
        XCTAssertEqual(plans.count, 1)
        let step = Step(stage: .easy, trigger: .time(90))
        let nested = Plan(name: "Easy", blocks: [.repeatBlock(rounds: 2, items: [.step(step)])])
        var flattened = [Plan(name: "Easy", steps: [step, Step(stage: .easy, trigger: .time(90))])]
        let nestedFile = TrainingFile(kind: .workout, title: "Easy", workouts: [.init(nested, id: "n")])
        try state.importTemplate(nestedFile, into: &flattened, start: nil)
        XCTAssertEqual(flattened.count, 2)
        XCTAssertEqual(flattened[0].rounds, 2)
    }

    func testLargeLapFilesRemainImportable() throws {
        let plan = Plan(name: "Many laps", steps: [
            Step(stage: .hard, trigger: .time(1)), Step(stage: .easy, trigger: .time(1))
        ], rounds: 501, finalRecovery: true)
        let record = run(plan, day: .now.addingDays(-1))
        XCTAssertEqual(record.engine.results.count, 1002)
        let csv = try XCTUnwrap(ActivityFiles.readCSV(ActivityFiles.csv([record])).first)
        XCTAssertEqual(csv.engine.results.count, 1002)
        let tcx = try XCTUnwrap(ActivityFiles.readTCX(XCTUnwrap(record.stravaTCX)).first)
        XCTAssertEqual(tcx.engine.results.count, 1002)
        XCTAssertEqual(try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(tcx)), tcx)
    }

    func testTCXLapSamplingGapIsNotAPause() throws {
        let xml = """
        <TrainingCenterDatabase><Activities><Activity Sport="Running">
        <Id>2026-03-12T09:00:00Z</Id>
        <Lap StartTime="2026-03-12T09:00:00Z"><TotalTimeSeconds>60</TotalTimeSeconds><DistanceMeters>200</DistanceMeters>
        <Track><Trackpoint><Time>2026-03-12T09:00:59Z</Time><DistanceMeters>197</DistanceMeters></Trackpoint></Track></Lap>
        <Lap StartTime="2026-03-12T09:01:00Z"><TotalTimeSeconds>60</TotalTimeSeconds><DistanceMeters>200</DistanceMeters>
        <Track><Trackpoint><Time>2026-03-12T09:01:00Z</Time><DistanceMeters>200</DistanceMeters></Trackpoint></Track></Lap>
        </Activity></Activities></TrainingCenterDatabase>
        """
        let record = try XCTUnwrap(ActivityFiles.readTCX(Data(xml.utf8)).first)
        XCTAssertTrue(record.trace.pauses.isEmpty)
        var boundary = record
        boundary.trace.pauses = [.init(elapsed: 60, meters: 200, duration: 12)]
        let restored = try XCTUnwrap(ActivityFiles.readTCX(XCTUnwrap(boundary.stravaTCX)).first)
        XCTAssertEqual(restored.trace.pauses, boundary.trace.pauses)
    }

    func testCSVAndTCXRoundTripRejectUnsafeXMLAndMissingValues() throws {
        let plan = Plan(name: "Private title", steps: [Step(stage: .easy, trigger: .time(1200))])
        let record = run(plan, day: Date.now.addingDays(-1))
        var simulated = record
        simulated.isSimulated = true
        let csv = ActivityFiles.csv([record, simulated])
        XCTAssertFalse(String(decoding: csv, as: UTF8.self).contains("Private title"))
        let results = try ActivityFiles.readCSV(csv)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].engine.meters, 2500)
        XCTAssertEqual(results[0].engine.elapsed, 1200)
        XCTAssertEqual(results[0].engine.results.first?.step.stage, .easy)
        XCTAssertNil(results[0].averageHeart)
        let tcx = try XCTUnwrap(record.stravaTCX)
        let activity = try XCTUnwrap(ActivityFiles.readTCX(tcx).first)
        XCTAssertEqual(activity.engine.meters, 2500)
        XCTAssertEqual(activity.engine.elapsed, 1200)
        XCTAssertEqual(activity.trace.pauses.first?.duration ?? 0, 16, accuracy: 0.01)
        XCTAssertEqual(LibraryMerge.runKey(activity), LibraryMerge.runKey(record))
        XCTAssertThrowsError(try ActivityFiles.readTCX(Data("<!DOCTYPE activity><activity/>".utf8)))
        XCTAssertThrowsError(try ActivityFiles.readCSV(Data("start,meters\nbad,NaN".utf8)))
        XCTAssertThrowsError(try ActivityFiles.readCSV(Data(String(decoding: csv, as: UTF8.self)
            .replacingOccurrences(of: "1200.0", with: "nan").utf8)))
    }

    func testProvisionalBaselineFitsAvailabilityAndWatch() throws {
        let sync = MockSync()
        let coach = make(sync: sync)
        var goal = RunGoal()
        let originalGoal = try JSONEncoder().encode(goal)
        XCTAssertFalse(String(decoding: originalGoal, as: UTF8.self).contains("usualRuns"))
        XCTAssertEqual(try JSONDecoder().decode(RunGoal.self, from: originalGoal).weeklyFrequency, 3)
        goal.days = Set(1...7)
        goal.metres = 21097.5
        goal.usualRuns = 1
        XCTAssertEqual(goal.week(start: .now, longest: 15).count, 1)
        goal.usualRuns = 3
        goal.needsRun = true
        var state = TrainingState()
        try state.schedule.replaceGoal(goal, history: [])
        XCTAssertEqual(state.schedule.sessions.count, 1)
        let baseline = try XCTUnwrap(state.schedule.sessions.first)
        XCTAssertTrue(coach.saveTraining(state))
        XCTAssertEqual(sync.sentPlansHistory.last?.first?.scheduledDay, baseline.day)
        XCTAssertNil(state.suggestion(history: []))
        let run = run(baseline.plan, day: .now)
        state.checkins[run.id] = .hard
        let change = try XCTUnwrap(state.suggestion(history: [run]))
        state.checkins[run.id] = .pain
        XCTAssertTrue(coach.saveTraining(state))
        XCTAssertFalse(change.matches(coach.training, history: [run]))
        state.checkins[run.id] = .hard
        XCTAssertTrue(change.changed.allSatisfy { $0.minutes <= 9 && $0.day >= baseline.day.addingDays(2) })
        XCTAssertFalse(change.changed.isEmpty)
        XCTAssertTrue(state.schedule.goal?.needsRun == true)
        state.accept(change.schedule, label: "Baseline")
        XCTAssertTrue(state.undo?.goal?.needsRun == true)
        XCTAssertFalse(try XCTUnwrap(state.schedule.goal).needsRun)
    }

    private func week() throws -> (TrainingState, [Record]) {
        var goal = RunGoal()
        goal.started = Date.now.trainingDay.addingDays(-6)
        goal.level = .regular
        goal.baselineMinutes = 20
        goal.days = Set(1...7)
        var state = TrainingState()
        try state.schedule.replaceGoal(goal, history: [])
        let history = state.schedule.sessions.map { run($0.plan, day: $0.day) }
        for record in history { state.checkins[record.id] = .comfortable }
        return (state, history.reversed())
    }

    func testProgressNeedsRepeatedMeasuredEffortsAndConsent() throws {
        var (state, history) = try week()
        let longer = try XCTUnwrap(state.suggestion(history: history))
        XCTAssertEqual(longer.changed.map(\.minutes), [20,20,22])
        XCTAssertEqual(state.schedule.week, 1)
        XCTAssertEqual(state.suggestion(history: [history[0]])?.changed.last?.minutes, 20)
        history[2].isSimulated = true
        XCTAssertEqual(state.suggestion(history: history)?.changed.last?.minutes, 20)
        state.checkins[history[0].id] = .hard
        XCTAssertEqual(state.suggestion(history: history)?.changed.last?.minutes, 15)
        state.checkins[history[0].id] = .pain
        XCTAssertTrue(state.suggestion(history: history)?.schedule.paused == true)
        XCTAssertTrue(state.suggestion(history: history)?.changed.isEmpty == true)
        var zero = history[0]
        zero = run(zero.engine.plan, day: zero.date, meters: 0)
        state.checkins[zero.id] = .comfortable
        XCTAssertFalse(state.measured(in: [zero]).contains(zero))
    }

    func testBaselineFeedbackAndMovedFirstRun() throws {
        var (state, history) = try week()
        let easy = history[0]
        XCTAssertEqual(state.recentBaseline(in: history)?.id, easy.id)
        state.schedule.goal?.baselineID = easy.id
        state.checkins[easy.id] = .pain
        XCTAssertTrue(state.measured(in: [easy]).isEmpty)
        XCTAssertNil(state.recentBaseline(in: [easy]))
        let hard = run(Plan(name: "Hard", steps: [Step(stage: .hard, trigger: .time(1200))]), day: easy.date)
        state.checkins[hard.id] = .comfortable
        XCTAssertNil(state.recentBaseline(in: [hard]))
        var newGoal = RunGoal()
        newGoal.needsRun = true
        newGoal.days = Set(1...7)
        try state.schedule.replaceGoal(newGoal, history: history)
        XCTAssertEqual(state.schedule.sessions.count, 4)
        let moved = Date().trainingDay.addingDays(9)
        state.schedule.sessions[3].day = moved
        let record = run(state.schedule.sessions[3].plan, day: moved)
        history.insert(record, at: 0)
        state.checkins[record.id] = .comfortable
        let change = try XCTUnwrap(state.suggestion(history: history, now: moved.addingDays(1)))
        XCTAssertEqual(change.schedule.goal?.baselineID, record.id)
    }

    func testMissedOpeningCanUseAnotherComfortableEasyRun() throws {
        var goal = RunGoal()
        goal.needsRun = true
        goal.started = Date.now.trainingDay.addingDays(-10)
        goal.days = Set(1...7)
        var state = TrainingState()
        try state.schedule.replaceGoal(goal, history: [])
        let alternate = run(PlannedRun.easy(on: .now, minutes: 20, walking: false).plan, day: .now.addingDays(-2))
        XCTAssertNil(state.suggestion(history: [alternate]))
        state.checkins[alternate.id] = .comfortable
        let change = try XCTUnwrap(state.suggestion(history: [alternate]))
        XCTAssertEqual(change.schedule.goal?.baselineID, alternate.id)
        XCTAssertTrue(change.schedule.sessions[0].skipped)
        XCTAssertFalse(state.schedule.sessions[0].skipped)
    }

    func testMilestoneAndEventLimitProgression() throws {
        var (state, history) = try week()
        XCTAssertEqual(state.milestone(in: history), 5000)
        state.schedule.goal?.metres = 2000
        XCTAssertNotNil(state.goalEffort(in: history))
        XCTAssertEqual(state.suggestion(history: history)?.changed.last?.minutes, 20)
        state.schedule.goal?.aim = .steady
        XCTAssertNil(state.goalEffort(in: history))
        state.schedule.goal?.metres = 42195
        state.schedule.goal?.event = Date().addingDays(4)
        let week = try XCTUnwrap(state.suggestion(history: history))
        XCTAssertTrue(week.changed.allSatisfy { $0.day < Date().trainingDay.addingDays(4) && $0.minutes <= 20 })
        XCTAssertNil(week.schedule.goal?.targetSeconds)
    }

    func testHoldingPreservesEachShortDay() throws {
        var (state, history) = try week()
        let day = state.schedule.sessions[1].day
        state.schedule.sessions[1] = .easy(on: day, minutes: 12, walking: true)
        let change = try XCTUnwrap(state.suggestion(history: history))
        XCTAssertEqual(change.title, "Hold steady")
        XCTAssertEqual(change.changed.map(\.minutes), [20,12,20])
        XCTAssertTrue(change.changed[1].plan.steps.contains { $0.stage == .walk })
    }

    func testPrivatePromptRangesGoalWeekAndRevision() throws {
        var (state, history) = try week()
        let pending = PlannedRun.easy(on: Date().trainingDay, minutes: 20, walking: true)
        state.schedule.sessions.append(pending)
        var sim = history[0]
        sim.isSimulated = true
        history.append(sim)
        let now = Date()
        for window in AdviceRequest.Window.allCases {
            let dates = window.dates(from: now.addingDays(-6), through: now, now: now)
            for question in AdviceRequest.Question.allCases {
                let request = try AdviceRequest(state: state, history: history, question: question,
                                                dates: dates, includePace: false, miles: false, now: now)
                XCTAssertEqual(request.count, 3)
                let prompt = try request.prompt
                XCTAssertFalse(prompt.contains("pace"))
                XCTAssertFalse(prompt.contains("heart"))
                XCTAssertFalse(prompt.contains(history[0].id.uuidString))
                XCTAssertTrue(request.facts.allSatisfy { prompt.contains($0) })
                let good = try request.example.data()
                _ = try request.review(good)
                if question == .adjust {
                    var edit = request.example
                    let shorter = Plan(name: "Easy effort", steps: [Step(stage: .easy, trigger: .time(900))])
                    edit.workouts?[0] = .init(shorter, id: "run1")
                    guard case let .week(change) = try request.review(edit.data()) else { return XCTFail("Wrong reply") }
                    XCTAssertEqual(change.schedule.week, state.schedule.week)
                    XCTAssertEqual(change.schedule.sessions.dropLast(), state.schedule.sessions.dropLast())
                    XCTAssertEqual(change.changed.map(\.minutes), [15])
                    XCTAssertTrue(change.changed[0].plan.steps.contains { $0.stage == .walk })
                    XCTAssertTrue(change.matches(state, history: history, now: now))
                    XCTAssertFalse(change.matches(state, history: history, now: now.addingDays(1)))
                    XCTAssertFalse(change.matches(state, history: history + [run(pending.plan, day: now)], now: now))
                }
                var bad = request.example
                bad.base = "old"
                XCTAssertThrowsError(try request.review(bad.data()))
                if question != .goal {
                    let hard = Plan(name: "Easy effort", steps: [Step(stage: .hard, trigger: .time(3600))])
                    bad = request.example
                    bad.workouts?[0] = TrainingFile.Workout(hard, id: "run1")
                    XCTAssertThrowsError(try request.review(bad.data()))
                }
                XCTAssertThrowsError(try request.review(Data("not JSON".utf8)))
            }
        }
        state.revision = UUID()
        XCTAssertThrowsError(try AdviceRequest(state: state, history: [sim], question: .week,
                                               dates: now.addingDays(-1)..<now, includePace: true, miles: true))
    }
}
