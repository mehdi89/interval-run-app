import SwiftUI

/// Rolling local-calendar windows. A week here is seven dates ending today.
struct RunOverview {
    enum Period: String, CaseIterable {
        case days = "7 days", weeks = "4 weeks", months = "12 months"
    }

    struct Bucket: Identifiable {
        let id: Date
        var meters = 0.0
        var runs = 0
    }

    let simulated: Bool
    private(set) var buckets: [Bucket]
    private(set) var runs = 0
    private(set) var measured = 0
    private(set) var seconds = 0.0
    private(set) var meters = 0.0
    private var measuredSeconds = 0.0

    var pace: Double? { meters > 0 ? measuredSeconds * 1000 / meters : nil }

    init(_ history: [Record], period: Period, now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let month = calendar.dateInterval(of: .month, for: today)?.start ?? today
        let starts: [Date]
        switch period {
        case .days:
            starts = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        case .weeks:
            starts = (0..<4).compactMap { calendar.date(byAdding: .day, value: $0 * 7 - 27, to: today) }
        case .months:
            starts = (-11...0).compactMap { calendar.date(byAdding: .month, value: $0, to: month) }
        }
        buckets = starts.map { Bucket(id: $0) }
        #if DEBUG
        simulated = !history.isEmpty && history.allSatisfy(\.isSimulated)
        #else
        simulated = false
        #endif
        for record in history where record.isSimulated == simulated && record.date <= now && record.engine.elapsed > 0 {
            guard let index = starts.lastIndex(where: { $0 <= record.date }) else { continue }
            runs += 1
            seconds += record.engine.elapsed
            buckets[index].runs += 1
            guard record.engine.meters > 0 else { continue }
            measured += 1
            meters += record.engine.meters
            measuredSeconds += record.engine.elapsed
            buckets[index].meters += record.engine.meters
        }
    }
}

struct HistoryTotals: View {
    let history: [Record]
    let miles: Bool
    @State private var period = RunOverview.Period.weeks
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.calendar) private var calendar
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { scheme == .dark ? RunTheme.lime : .black }
    private var subtitle: Color { Color.primary.opacity(0.78) }

    var body: some View {
        VStack(spacing: 14) {
            Picker("Period", selection: $period) {
                ForEach(RunOverview.Period.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("history.period")
            TimelineView(.everyMinute) { _ in
                totals(RunOverview(history, period: period, calendar: calendar))
            }
        }
    }

    private func totals(_ data: RunOverview) -> some View {
        let unit = RunFormat.unit(miles)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 12) {
            layout {
                Text("Total distance").font(.headline)
                if !type.isAccessibilitySize { Spacer() }
                if data.simulated {
                    Text("Simulated").font(.caption.bold()).foregroundStyle(scheme == .dark ? Color.orange : subtitle)
                }
            }
            Text(RunFormat.distance(data.meters, miles: miles, showZero: data.runs == 0))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit().foregroundStyle(ink)
                .accessibilityIdentifier("history.distance")
            if data.measured > 0 {
                if let start = data.buckets.first?.id {
                    let date = Date.FormatStyle.dateTime.month(.abbreviated).day()
                    let range = period == .months ? start.formatted(.dateTime.month().year()) :
                        start.formatted(date)
                    let interval = period == .days ? "Daily" : period == .weeks ? "Weekly" : "Monthly"
                    Text(interval + " · " + range + " – " + Date.now.formatted(date))
                        .font(.subheadline).foregroundStyle(subtitle)
                }
                distanceBars(data)
            } else {
                Text(data.runs == 0 ? "No runs in this period." : "No distance recorded in this period.")
                    .font(.subheadline).foregroundStyle(subtitle)
            }
            Divider()
            layout {
                stat("Runs", "\(data.runs)")
                stat("Active time", RunFormat.clock(data.seconds))
                stat("Avg pace /\(unit)", RunFormat.pace(data.pace, miles: miles))
            }
            if data.measured > 0 && data.measured < data.runs {
                Text("Pace uses only runs with distance.").font(.footnote).foregroundStyle(subtitle)
            }
        }
        .trainingCard(scheme == .dark ? RunTheme.darkSurface : RunTheme.lime)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.totals")
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(subtitle)
            Text(value).font(.system(.headline, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func distanceBars(_ data: RunOverview) -> some View {
        let peak = data.buckets.map(\.meters).max() ?? 0
        return HStack(alignment: .bottom, spacing: period == .months ? 5 : 10) {
            ForEach(data.buckets) { bucket in
                let distance = RunFormat.distanceNumber(bucket.meters, miles: miles)
                VStack(spacing: 6) {
                    if period != .months && !type.isAccessibilitySize {
                        Text(distance).font(.caption.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                    }
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.09))
                        if bucket.meters > 0 {
                            RoundedRectangle(cornerRadius: 5).fill(ink)
                                .frame(height: max(2, 66 * bucket.meters / peak))
                        }
                    }
                    .frame(height: 66)
                    Text(bucketLabel(bucket.id))
                        .font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .foregroundStyle(subtitle)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(bucketTitle(bucket.id))
                .accessibilityValue(bucket.runs == 0 ? "No runs" : bucket.meters == 0 ? "No distance recorded" :
                    RunFormat.distance(bucket.meters, miles: miles))
            }
        }
    }

    private func bucketTitle(_ date: Date) -> String {
        switch period {
        case .days: date.formatted(.dateTime.month().day())
        case .weeks: "Week starting " + date.formatted(.dateTime.month().day())
        case .months: date.formatted(.dateTime.month(.wide).year())
        }
    }

    private func bucketLabel(_ date: Date) -> String {
        switch period {
        case .days: date.formatted(.dateTime.weekday(.narrow))
        case .weeks: date.formatted(.dateTime.month(.abbreviated).day())
        case .months: date.formatted(.dateTime.month(.narrow))
        }
    }
}

struct HistoryGoal: View {
    @ObservedObject var coach: Coach
    let miles: Bool
    @State private var setup = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let plan = coach.training.schedule
        if let goal = plan.goal {
            let best = coach.training.measured(in: coach.history).map(\.engine.meters).max()
            NavigationLink { MyPlan(coach: coach) } label: {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Label(goal.title(miles) + " goal", systemImage: "target").font(.title3.bold())
                        Spacer()
                        Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
                    }
                    Text(Self.goalDetail(goal, plan: plan)).font(.subheadline).foregroundStyle(.secondary)
                    if let best {
                        ProgressView(value: min(1, best / goal.metres))
                            .tint(scheme == .dark ? RunTheme.recovery : .blue)
                        Text(RunFormat.distance(best, miles: miles) + " · Longest comfortable run")
                            .font(.subheadline.bold())
                    } else {
                        Text("Mark a completed run as comfortable to track your longest effort.")
                            .font(.subheadline)
                    }
                }
                .trainingCard()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("history.goal")
        } else {
            Button { setup = true } label: {
                HStack {
                    Label("Set a running goal", systemImage: "target").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .trainingCard()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("history.setGoal")
            .sheet(isPresented: $setup) { GoalSetup(coach: coach) }
        }
    }

    static func goalDetail(_ goal: RunGoal, plan: TrainingSchedule) -> String {
        let status = plan.reached ? "Goal reached" : plan.paused ? "Paused" : "Week \(plan.week)"
        let target = goal.aim == .time ? goal.targetSeconds.map { "Target " + RunFormat.duration($0) } : nil
        let day = goal.event?.formatted(.dateTime.month().day().year())
        return [status, target ?? goal.aim.rawValue, day].compactMap { $0 }.joined(separator: " · ")
    }
}
