import SwiftUI
import Charts
import RunCore

struct TrendCard: View {
    let records: [Record]
    let miles: Bool
    var compact = false
    @State private var easy = false

    private struct Reading: Identifiable {
        let id: UUID
        let date: Date
        let hard: Double?
        let easy: Double?
    }

    var body: some View {
        let walks = records.first?.engine.results.contains { $0.step.stage == .walk } == true
            && records.first?.engine.results.contains { $0.step.stage == .easy } == false
        let readings = records.map { record in
            Reading(id: record.id, date: record.date, hard: record.progressPace,
                    easy: compact ? nil : (walks ? record.metrics.averageWalkPace : record.metrics.averageEasyPace))
        }
        let hasEasy = readings.filter { $0.easy != nil }.count >= 2
        let showEasy = easy && hasEasy
        let series = readings.filter { (showEasy ? $0.easy : $0.hard) != nil }
        let unit = RunFormat.unit(miles)
        if let first = series.first, let last = series.last, let run = records.last,
           let a = showEasy ? first.easy : first.hard, let b = showEasy ? last.easy : last.hard {
            let plan = run.engine.plan
            let metric = plan.open || plan.expectedHardCount > 0 ? "Hard pace" : "Overall pace"
            let source = run.isSimulated ? " · Simulated" : ""
            VStack(alignment: .leading, spacing: compact ? 5 : 10) {
                if compact {
                    Text(metric + " · First to latest" + source).font(.subheadline.bold())
                } else {
                    Text("Your progress").font(.headline)
                    Text(plan.name + source).font(.subheadline)
                }
                if hasEasy {
                    Picker("Progress pace", selection: $easy) {
                        Text(metric).tag(false)
                        Text(walks ? "Walk pace" : "Easy pace").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("history.progressFilter")
                } else if !compact {
                    Text(metric).font(.caption.bold())
                }
                Text(RunFormat.paceChange(from: a, to: b, miles: miles))
                    .font(compact ? .title3.bold() : .title2.bold())
                Text("\(RunFormat.pace(a, miles: miles)) → \(RunFormat.pace(b, miles: miles)) /\(unit) · \(series.count) runs")
                    .font(.subheadline.monospacedDigit())
                Chart(series) { item in
                    if let pace = showEasy ? item.easy : item.hard {
                        LineMark(x: .value("Run", item.date), y: .value("Pace", -pace))
                            .symbol(.circle)
                            .foregroundStyle(.black)
                            .accessibilityLabel(item.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue("\(RunFormat.pace(pace, miles: miles)) per \(unit)")
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartXScale(range: .plotDimension(padding: 10))
                .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 8))
                .frame(height: compact ? 48 : 88)
                HStack {
                    Text(first.date, format: .dateTime.day().month())
                    Spacer()
                    Text(last.date, format: .dateTime.day().month())
                }
                .font(.caption)
                if plan.open { Text("Open runs can have different effort lengths.").font(.caption) }
            }
            .foregroundStyle(.black)
            .padding(compact ? 14 : 18)
            .background(showEasy ? RunTheme.recovery : RunTheme.lime, in: RoundedRectangle(cornerRadius: 24))
            .environment(\.colorScheme, .light)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("history.trendCard")
        }
    }
}

struct HistoryView: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !coach.history.isEmpty {
                        HistoryTotals(history: coach.history, miles: miles)
                    } else {
                        ContentUnavailableView("No runs yet", systemImage: "figure.run",
                            description: Text("Finish a workout to see your distance, pace and active time here."))
                    }
                    HistoryGoal(coach: coach, miles: miles)
                    if !coach.history.isEmpty {
                        Text("Recent runs").font(.title2.bold()).padding(.top, 4)
                        ForEach(coach.history.prefix(3)) { record in
                            Button { coach.selected = record } label: {
                                HistoryRow(record: record, miles: miles)
                            }
                            .buttonStyle(PressFeedbackButtonStyle())
                            .accessibilityIdentifier("history.recent.\(record.id)")
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { AdviceView(coach: coach) } label: { Label("Ask ChatGPT", systemImage: "sparkles") }
                        .accessibilityIdentifier("history.advice")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { DataHub(coach: coach) } label: { Label("Export and restore", systemImage: "square.and.arrow.up") }
                }
                if !coach.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink("All runs") { RunList(coach: coach) }
                            .accessibilityIdentifier("history.allRuns")
                    }
                }
            }
        }
    }
}

private struct RunList: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false
    @State private var filter: UUID?
    @State private var removing: Record?

    private var runs: [Record] { coach.history }

    private var configurations: [Record] {
        runs.reduce(into: [Record]()) { result, run in
            if !result.contains(where: { $0.sameWorkout(as: run) }) {
                result.append(run)
            }
        }
    }

    private func trendMatches(in shown: [Record]) -> [Record] {
        for candidate in shown where candidate.comparable {
            let matched = candidate.matching(shown)
            if matched.count > 1 {
                return matched
            }
        }
        return []
    }

    var body: some View {
        let list = runs
        let chosen = list.first { $0.id == filter }
        let shown = chosen.map { choice in list.filter { choice.sameWorkout(as: $0) } } ?? list
        let matches = trendMatches(in: shown)

        Group {
            if list.isEmpty {
                ContentUnavailableView(
                    "No runs yet",
                    systemImage: "figure.run",
                    description: Text("Finish a workout to see your splits and progress.")
                )
            } else {
                List {
                    Group {
                        if matches.count > 1 {
                            TrendCard(records: matches, miles: miles)
                                .id(filter)
                        } else {
                            Text("Repeat the same setup with distance tracking to compare hard pace.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 7, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                    Text(chosen?.engine.plan.name ?? "Recent runs")
                        .font(.title2.bold())
                        .foregroundStyle(Color(.label))
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 4, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, record in
                        Button {
                            coach.selected = record
                        } label: {
                            HistoryRow(record: record, miles: miles)
                        }
                        .buttonStyle(PressFeedbackButtonStyle(scale: 0.985, pressedOpacity: 0.9))
                        .accessibilityIdentifier("history.row.\(index)")
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) {
                                removing = record
                            }
                        }
                        .contextMenu {
                            Button("Delete run", systemImage: "trash", role: .destructive) {
                                removing = record
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("All runs")
        .toolbar {
            if !list.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("All workouts") { filter = nil }
                        ForEach(configurations) { item in
                            Button(item.engine.plan.name + " · " + RunFormat.summary(item.engine.plan, miles: miles) + (item.isSimulated ? " · Simulated" : "")) {
                                filter = item.id
                            }
                        }
                    } label: {
                        Label(
                            "Filter workouts",
                            systemImage: filter == nil
                                ? "slider.horizontal.3"
                                : "line.3.horizontal.decrease.circle.fill"
                        )
                    }
                    .accessibilityIdentifier("history.filterMenu")
                }
            }
        }
        .confirmationDialog(
            "Delete this run?",
            isPresented: Binding(
                get: { removing != nil },
                set: { if !$0 { removing = nil } }
            ),
            titleVisibility: .visible,
            presenting: removing
        ) { record in
            Button("Delete run", role: .destructive) {
                coach.delete(record)
                if filter == record.id {
                    filter = runs.first { $0.sameWorkout(as: record) }?.id
                }
            }
        } message: { record in
            Text("Remove \(record.engine.plan.name) from \(record.date.formatted(date: .abbreviated, time: .omitted))? Runs already saved to Apple Health stay in Health.")
        }
        .onChange(of: coach.history) { previous, updated in
            if let currentFilter = filter, !updated.contains(where: { $0.id == currentFilter }) {
                if let removed = previous.first(where: { $0.id == currentFilter }) {
                    filter = updated
                        .sorted { $0.date > $1.date }
                        .first { $0.sameWorkout(as: removed) }?.id
                } else {
                    filter = nil
                }
            }
        }
    }
}

private struct HistoryRow: View {
    let record: Record
    let miles: Bool
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let m = record.metrics
        let date = record.date.formatted(.dateTime.day().month())
        let unit = RunFormat.unit(miles)

        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(record.engine.plan.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if record.isSimulated {
                        Text("SIMULATED")
                            .font(.caption2.bold())
                            .tracking(0.6)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.16), in: Capsule())
                    }
                }
                Text("\(date) · \(RunFormat.clock(record.engine.elapsed)) · \(RunFormat.distance(record.engine.meters, miles: miles))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if !type.isAccessibilitySize { Spacer() }
            if let pace = m.averageHardPace {
                Text("\(RunFormat.pace(pace, miles: miles))/\(unit)")
                    .font(.subheadline.bold())
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            if !type.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}

struct SummaryView: View {
    let record: Record
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var appeared = false
    @State private var chartVisible = false
    @State private var confirmingDelete = false

    private var unit: String { RunFormat.unit(miles) }
    private var unitSpoken: String { miles ? "mile" : "kilometer" }
    private var cardColor: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    private let m: WorkoutMetrics
    private let intervals: [ReportInterval]
    private var isInHistory: Bool { coach.history.contains(where: { $0.id == record.id }) }

    init(record: Record, coach: Coach) {
        self.record = record
        self.coach = coach
        m = record.metrics
        intervals = record.intervals
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        header
                        paceCard
                        totals
                        if record.eligibleForTraining && isInHistory {
                            NavigationLink { EffortView(coach: coach, record: record) } label: {
                                HStack {
                                    Label(coach.training.checkins[record.id]?.rawValue ?? "How did it feel?", systemImage: "heart.text.square")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }.font(.headline).trainingCard()
                            }.buttonStyle(.plain).accessibilityIdentifier("summary.checkin")
                            NavigationLink {
                                AdviceView(coach: coach, record: record)
                            } label: {
                                HStack {
                                    Label("Analyze this run with ChatGPT", systemImage: "sparkles")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }.font(.headline).frame(minHeight: 44).trainingCard()
                            }.buttonStyle(.plain).accessibilityIdentifier("summary.advice")
                        }
                        if !intervals.isEmpty {
                            PaceProgression(rows: intervals, miles: miles).id("progression")
                            DurationChart(rows: intervals, miles: miles).id("performance")
                            if !m.matchedEfforts.isEmpty { fatigue.id("fatigue") }
                            recovery
                            IntervalTable(rows: intervals, heart: record.heart, miles: miles).id("breakdown")
                        }
                        if record.comparable {
                            let matches = record.matching(coach.history)
                            if matches.count > 1 {
                                TrendCard(records: matches, miles: miles).id("trend")
                            }
                        }
                        if !record.engine.plan.open,
                           let previous = coach.history.first(where: {
                               $0.date < record.date && $0.sameWorkout(as: record)
                           }) {
                            comparison(previous).id("comparison")
                        }
                        if record.samples.count > 1 {
                            heartChart.id("heartChart")
                        }
                        if record.canExport {
                            VStack(alignment: .leading, spacing: 6) {
                                StravaRunView(record: record)
                                Text("TCX export").font(.headline)
                                Text("Includes times, pauses, distances and recorded calories. GPS and heart rate stay private.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            .tint(.primary)
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(cardColor, in: RoundedRectangle(cornerRadius: 22))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                #if DEBUG
                .task {
                    let args = ProcessInfo.processInfo.arguments
                    if let idx = args.firstIndex(of: "--summary-scroll"), idx + 1 < args.count {
                        let target = args[idx + 1]
                        try? await Task.sleep(for: .milliseconds(350))
                        withAnimation(.none) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                    }
                }
                #endif
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    coach.dismissSummary()
                } label: {
                    Text("Done")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RunTheme.lime, in: Capsule())
                }
                .buttonStyle(PressFeedbackButtonStyle())
                .accessibilityIdentifier("summary.doneButton")
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.regularMaterial)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if record.canExport {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: RunExport(record: record), preview: SharePreview("Interval Run.tcx")) {
                            Label("Export TCX file", systemImage: "square.and.arrow.up")
                        }
                        .tint(.primary)
                    }
                }
                if isInHistory {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Delete run", systemImage: "trash", role: .destructive) {
                            confirmingDelete = true
                        }
                        .tint(.red)
                        .accessibilityIdentifier("summary.deleteButton")
                    }
                }
            }
            .confirmationDialog(
                "Delete this run?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete run", role: .destructive) {
                    coach.delete(record)
                }
            } message: {
                Text("Remove \(record.engine.plan.name) from local history? Runs already saved to Apple Health stay in Health.")
            }
        }
        .coachErrorAlert(coach)
    }

    private var header: some View {
        let complete = m.isCompletedAsPlanned
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) :
                    AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Text(record.engine.plan.name)
                        .font(.subheadline)
                    if record.isSimulated {
                        Text("SIMULATED")
                            .font(.caption2.bold())
                            .tracking(0.8)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.orange.opacity(0.16), in: Capsule())
                    }
                }
                Text(record.date, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(complete ? "Run complete" : "Run ended")
                    .font(.largeTitle.bold())
                    .accessibilityIdentifier("summary.title")
            }
            Spacer()
            Group {
                if complete {
                    Image(systemName: "checkmark")
                        .font(.title.bold())
                        .foregroundStyle(.black)
                        .frame(width: 58, height: 58)
                        .background(RunTheme.completed, in: Circle())
                        .scaleEffect(appeared || reduce ? 1 : 0.6)
                        .onAppear {
                            guard !reduce else {
                                appeared = true
                                return
                            }
                            withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) {
                                appeared = true
                            }
                        }
                } else {
                    Image(systemName: "flag.checkered")
                        .font(.title2.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 58, height: 58)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var paceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let change = m.finishChange {
                let delta = (change.secondsFaster * RunFormat.multiplier(miles)).rounded()
                let steady = abs(change.percentChange) < 2
                let title = steady ? "Steady finish" : (delta > 0 ? "Strong finish" : "Slower finish")
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title2.bold())
                        .accessibilityIdentifier("summary.finish")
                    Text(delta == 0 ? "First and last hard efforts matched pace." :
                            "Last hard effort was \(RunFormat.whole(abs(delta))) sec/\(unit) \(delta > 0 ? "faster" : "slower") than your first.")
                        .font(.subheadline)
                }
            }
            let stages = Set(intervals.map(\.stage))
            let tiles = [
                PaceTile(stage: .hard, pace: m.averageHardPace, count: m.completedHardCount),
                PaceTile(stage: .easy, pace: m.averageEasyPace, count: m.completedEasyCount),
                PaceTile(stage: .walk, pace: m.averageWalkPace, count: m.completedWalkCount)
            ].filter { stages.contains($0.stage) }
            let stacked = typeSize.isAccessibilitySize || (tiles.count > 2 && typeSize > .xLarge)
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) :
                AnyLayout(HStackLayout(alignment: .top, spacing: 10))
            layout {
                ForEach(tiles, id: \.stage) { tile in
                    paceTile(tile, compact: tiles.count > 2 && !stacked)
                }
            }
            if tiles.contains(where: { $0.pace == nil && $0.count > 0 }) {
                Text("Pace needs time and distance for each completed interval.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary.paceCard")
    }

    private struct PaceTile {
        let stage: Stage
        let pace: Double?
        let count: Int
    }

    private func paceTile(_ tile: PaceTile, compact: Bool) -> some View {
        let title = tile.stage == .hard ? "Hard run" : tile.stage.title
        let pace = RunFormat.pace(tile.pace, miles: miles)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased() + (compact ? "" : " PACE")).font(.caption.bold()).tracking(0.5)
            Text(pace)
                .font(.system(compact ? .title2 : .largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text("min/\(unit)").font(.subheadline.weight(.medium))
            Text(tile.count == 1 ? "1 interval" : "\(tile.count) intervals").font(.caption)
        }
        .foregroundStyle(.black)
        .padding(compact ? 10 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RunTheme.color(for: tile.stage), in: RoundedRectangle(cornerRadius: compact ? 16 : 22))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) pace, \(pace) per \(unitSpoken), \(tile.count) completed intervals")
    }

    private var totals: some View {
        VStack(spacing: 10) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 4))
            layout {
                stat("Distance", RunFormat.distance(record.engine.meters, miles: miles))
                stat("Duration", RunFormat.clock(record.engine.elapsed))
                stat("Calories", record.energy.map { RunFormat.whole($0) + " kcal" } ?? "—")
            }
            if !m.isCompletedAsPlanned, let expected = m.expectedHardCount, expected > 0 {
                Text("\(m.completedHardCount) of \(expected) hard efforts completed")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let average = record.averageHeart {
                Label("Average heart rate \(RunFormat.whole(average)) bpm", systemImage: "heart.fill")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach([Stage.easy, .walk], id: \.self) { stage in
                let changes = intervals.filter { $0.stage == stage }.compactMap { $0.recovery?.drop }
                if !changes.isEmpty {
                    let label = stage == .walk ? "Walks" : "Easy jogs"
                    let drop = (changes.reduce(0, +) / Double(changes.count)).rounded()
                    Text(drop == 0 ? "\(label) · Heart rate held steady on average" :
                        "\(label) · \(RunFormat.whole(abs(drop))) bpm average \(drop > 0 ? "drop" : "rise")")
                        .font(.footnote.bold())
                        .accessibilityIdentifier(stage == .walk ? "summary.walkRecovery" : "summary.easyRecovery")
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var fatigue: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Did you slow down?").font(.headline)
            Text("First and last completed hard efforts of the same length.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(m.matchedEfforts, id: \.trigger) { pair in
                if let trigger = pair.trigger {
                    let delta = (pair.secondsFaster * RunFormat.multiplier(miles)).rounded()
                    let percent = abs(pair.percentChange).formatted(.number.precision(.fractionLength(1)))
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(RunFormat.goal(trigger, miles: miles)) efforts")
                            .font(.subheadline.bold())
                        Text("First \(RunFormat.pace(pair.first, miles: miles))  →  Last \(RunFormat.pace(pair.last, miles: miles)) /\(unit)")
                            .font(.body.monospacedDigit())
                        Text(delta == 0 ? "Same pace" :
                             "\(RunFormat.whole(abs(delta)))s \(delta > 0 ? "faster" : "slower") · \(percent)% \(delta > 0 ? "less" : "more") time/\(unit)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let change = m.finishChange, change.percentChange <= -2,
               let fade = m.matchedEfforts.filter({ $0.percentChange >= 2 }).max(by: { $0.percentChange < $1.percentChange }),
               let trigger = fade.trigger {
                Text("You slowed on the \(RunFormat.goal(trigger, miles: miles)) efforts but finished faster than you started.")
                    .font(.subheadline)
            }
            if let spread = m.paceSpread {
                Text("Fastest to slowest hard effort · \(RunFormat.whole(spread * RunFormat.multiplier(miles))) sec/\(unit) apart")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private var recovery: some View {
        let measured = intervals.filter { $0.recovery != nil }
        if !measured.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Heart rate recovery").font(.headline)
                Text("First and last readings during each recovery, in bpm.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(measured) { row in
                    if let pulse = row.recovery {
                        let drop = pulse.drop.rounded()
                        LabeledContent(row.label) {
                            Text("\(RunFormat.whole(pulse.first)) → \(RunFormat.whole(pulse.last)) · \(drop == 0 ? "steady" : "\(RunFormat.whole(abs(drop))) \(drop > 0 ? "down" : "up")")")
                                .monospacedDigit()
                        }
                        .font(.subheadline)
                    }
                }
            }
            .padding(18)
            .background(cardColor, in: RoundedRectangle(cornerRadius: 22))
            .accessibilityIdentifier("summary.recovery")
        }
    }

    private func comparison(_ previous: Record) -> some View {
        let prevM = previous.metrics
        let currM = m
        let prevDist = RunFormat.distance(previous.engine.meters, miles: miles)
        let currDist = RunFormat.distance(record.engine.meters, miles: miles)

        return VStack(alignment: .leading, spacing: 12) {
            Text("Same setup").font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Metric").gridColumnAlignment(.leading)
                    Text("Previous")
                    Text("This run")
                }
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

                comparisonRow(
                    title: "Distance",
                    previous: prevDist,
                    current: currDist,
                    spokenMetric: "Distance"
                )

                if let expected = currM.expectedHardCount, expected > 0 {
                    let prevExpected = prevM.expectedHardCount ?? expected
                    comparisonRow(
                        title: "Efforts",
                        previous: "\(prevM.completedHardCount) / \(prevExpected)",
                        current: "\(currM.completedHardCount) / \(expected)",
                        spokenMetric: "Completed hard efforts"
                    )
                }

                if currM.isComparable && prevM.isComparable {
                    comparisonRow(
                        title: "Hard /\(unit)",
                        previous: RunFormat.pace(prevM.averageHardPace, miles: miles),
                        current: RunFormat.pace(currM.averageHardPace, miles: miles),
                        spokenMetric: "Average hard pace per \(unitSpoken)"
                    )

                    if let before = prevM.averageEasyPace, let after = currM.averageEasyPace,
                       currM.isCompletedAsPlanned && prevM.isCompletedAsPlanned {
                        comparisonRow(
                            title: "Easy /\(unit)",
                            previous: RunFormat.pace(before, miles: miles),
                            current: RunFormat.pace(after, miles: miles),
                            spokenMetric: "Average easy pace per \(unitSpoken)"
                        )
                    }

                    if let before = prevM.averageWalkPace, let after = currM.averageWalkPace,
                       currM.isCompletedAsPlanned && prevM.isCompletedAsPlanned {
                        comparisonRow(title: "Walk /\(unit)", previous: RunFormat.pace(before, miles: miles),
                                      current: RunFormat.pace(after, miles: miles),
                                      spokenMetric: "Average walking pace per \(unitSpoken)")
                    }

                    if let before = prevM.paceSpread, let after = currM.paceSpread {
                        let beforeText = RunFormat.clock((before * RunFormat.multiplier(miles)).rounded())
                        let afterText = RunFormat.clock((after * RunFormat.multiplier(miles)).rounded())
                        comparisonRow(
                            title: "Pace spread",
                            previous: beforeText,
                            current: afterText,
                            spokenMetric: "Pace spread"
                        )
                    }

                    if let a = prevM.averageHardPace, let b = currM.averageHardPace, abs(a - b) <= 10,
                       let before = prevM.averageHardHeartRate, let after = currM.averageHardHeartRate {
                        comparisonRow(
                            title: "Effort bpm",
                            previous: RunFormat.whole(before),
                            current: RunFormat.whole(after),
                            spokenMetric: "Average effort heart rate"
                        )
                    }

                    if let before = prevM.averageRecoveryHeartRate, let after = currM.averageRecoveryHeartRate {
                        comparisonRow(
                            title: "Recovery bpm",
                            previous: RunFormat.whole(before),
                            current: RunFormat.whole(after),
                            spokenMetric: "Average recovery heart rate"
                        )
                    }
                }
            }
            .font(.subheadline.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            if currM.isComparable && prevM.isComparable {
                Text("Pace spread compares your fastest and slowest efforts. Heart rates are interval averages. Effort heart rates appear when paces are within \(miles ? "16 sec/mi" : "10 sec/km").")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 22))
        .accessibilityIdentifier("summary.comparison")
    }

    private func comparisonRow(title: String, previous: String, current: String, spokenMetric: String) -> some View {
        GridRow {
            Text(title)
            Text(previous)
            Text(current)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spokenMetric): previous \(previous), this run \(current)")
    }

    private var heartChart: some View {
        let minHR = record.samples.min()
        let maxHR = record.samples.max()
        let avgHR = record.averageHeart
        let chartSummary = "Average \(RunFormat.whole(avgHR)) beats per minute, range \(RunFormat.whole(minHR)) to \(RunFormat.whole(maxHR)) beats per minute"

        return VStack(alignment: .leading, spacing: 12) {
            Text("Heart rate · bpm").font(.headline)
            Chart(record.samples.indices, id: \.self) { i in
                LineMark(x: .value("Sample", i), y: .value("BPM", record.samples[i]))
                    .foregroundStyle(.red)
            }
            .chartXAxis(.hidden)
            .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 10))
            .frame(height: 152)
            .padding(.vertical, 6)
            .mask(alignment: .leading) {
                Rectangle().scaleEffect(x: chartVisible || reduce ? 1 : 0, y: 1, anchor: .leading)
            }
            .onAppear {
                guard !reduce else {
                    chartVisible = true
                    return
                }
                chartVisible = false
                withAnimation(.easeOut(duration: 0.85)) {
                    chartVisible = true
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Heart rate chart")
            .accessibilityValue(chartSummary)
        }
        .padding(18)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 22))
        .accessibilityIdentifier("summary.heartChart")
    }
}
