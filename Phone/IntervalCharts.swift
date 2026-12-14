import Charts
import RunCore
import SwiftUI

private enum IntervalFilter: String, CaseIterable {
    case all = "All", hard = "Hard", easy = "Easy", walk = "Walk"

    func includes(_ stage: Stage) -> Bool {
        switch self {
        case .all: true
        case .hard: stage == .hard
        case .easy: stage == .easy
        case .walk: stage == .walk
        }
    }
}

private struct IntervalPicker: View {
    @Binding var filter: IntervalFilter
    let rows: [ReportInterval]
    var chart = false

    var body: some View {
        let options = IntervalFilter.allCases.filter { item in rows.contains { item.includes($0.stage) } }
        if options.count > 2 || (!chart && options.count == 2 && rows.contains { !options[1].includes($0.stage) }) {
            Picker(chart ? "Pace series" : "Interval type", selection: $filter) {
                ForEach(options, id: \.self) { item in
                    Text(chart && options.count == 3 && item == .all ? "Both" : item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
            .accessibilityIdentifier(chart ? "summary.paceFilter" : "summary.intervalFilter")
        }
    }
}

struct PaceProgression: View {
    let rows: [ReportInterval]
    let miles: Bool
    @State private var filter = IntervalFilter.all
    @State private var selection: Int?
    private var unit: String { RunFormat.unit(miles) }

    var body: some View {
        let efforts = rows.filter { $0.stage == .hard || $0.stage == .easy || $0.stage == .walk }
        let available = efforts.filter { filter.includes($0.stage) && $0.split.completed && $0.pace != nil }
        if !efforts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pace progression").font(.headline)
                IntervalPicker(filter: $filter, rows: efforts, chart: true)
                if available.isEmpty {
                    Text("No completed intervals with measured pace in this view.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    let index = available.firstIndex { $0.id == selection } ?? 0
                    let current = available[index]
                    HStack(spacing: 16) {
                        if available.contains(where: { $0.stage == .hard }) {
                            Label("Hard run", systemImage: "circle.fill").foregroundStyle(RunTheme.lime)
                        }
                        if available.contains(where: { $0.stage == .easy }) {
                            Label("Easy jog", systemImage: "diamond.fill").foregroundStyle(RunTheme.recovery)
                        }
                        if available.contains(where: { $0.stage == .walk }) {
                            Label("Walk", systemImage: "square.fill").foregroundStyle(RunTheme.walk)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    chart(available, selected: current)
                    Text("min/\(unit) · Faster is higher. Tap a point to inspect it.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Button {
                            selection = available[max(0, index - 1)].id
                        } label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .disabled(index == 0)
                        .accessibilityLabel("Previous interval")
                        .accessibilityIdentifier("summary.previousInterval")
                        VStack(spacing: 3) {
                            Text("\(current.label) · \(RunFormat.clock(current.split.seconds))")
                                .font(.subheadline.weight(.medium))
                            Text("\(RunFormat.pace(current.pace, miles: miles)) /\(unit)")
                                .font(.title3.bold().monospacedDigit())
                                .foregroundStyle(RunTheme.color(for: current.stage))
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("summary.selection")
                        Button {
                            selection = available[min(available.count - 1, index + 1)].id
                        } label: {
                            Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .disabled(index == available.count - 1)
                        .accessibilityLabel("Next interval")
                        .accessibilityIdentifier("summary.nextInterval")
                    }
                    .tint(.white)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    if !current.segments.isEmpty { windows(current) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .background(RunTheme.activeBackground, in: RoundedRectangle(cornerRadius: 22))
            .environment(\.colorScheme, .dark)
            .onChange(of: filter) { selection = nil }
        }
    }

    private func chart(_ values: [ReportInterval], selected: ReportInterval) -> some View {
        Chart {
            RuleMark(x: .value("Selection", selected.id + 1))
                .foregroundStyle(.white.opacity(0.3))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                .accessibilityHidden(true)
            ForEach(values) { row in
                if let pace = row.pace {
                    LineMark(x: .value("Interval", row.id + 1), y: .value("Pace", -pace),
                             series: .value("Stage", row.stage.rawValue))
                        .foregroundStyle(RunTheme.color(for: row.stage))
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .accessibilityHidden(true)
                    PointMark(x: .value("Interval", row.id + 1), y: .value("Pace", -pace))
                        .symbol(row.stage == .hard ? BasicChartSymbolShape.circle : (row.stage == .walk ? .square : .diamond))
                        .symbolSize(row.id == selected.id ? 110 : 42)
                        .foregroundStyle(RunTheme.color(for: row.stage))
                        .accessibilityLabel(row.label)
                        .accessibilityValue("\(RunFormat.pace(pace, miles: miles)) per \(unit)")
                }
            }
        }
        .chartXScale(range: .plotDimension(padding: 10))
        .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 16))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine().foregroundStyle(.white.opacity(0.16))
                AxisValueLabel {
                    if let value = mark.as(Double.self) {
                        Text(RunFormat.pace(-value, miles: miles)).foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { mark in
                AxisValueLabel {
                    if let index = mark.as(Int.self), index > 0, index <= rows.count {
                        Text("\(index)").foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
        }
        .chartXSelection(value: Binding<Int?>(get: { selection.map { $0 + 1 } }, set: { position in
            guard let position else { return }
            selection = values.min { abs($0.id + 1 - position) < abs($1.id + 1 - position) }?.id
        }))
        .frame(height: 178)
        .accessibilityIdentifier("summary.progression")
    }

    private func windows(_ row: ReportInterval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Inside \(row.label) · min/\(unit)").font(.subheadline.bold())
                .accessibilityIdentifier("summary.windows")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(row.segments) { segment in
                        VStack(spacing: 4) {
                            Text(RunFormat.pace(segment.pace, miles: miles))
                                .font(.headline).foregroundStyle(RunTheme.color(for: row.stage))
                            Text("\(RunFormat.clock(segment.id.rounded()))–\(RunFormat.clock(segment.end.rounded()))")
                                .font(.caption)
                        }
                        .monospacedDigit()
                        .padding(10)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .id(row.id)
    }
}

struct DurationChart: View {
    let rows: [ReportInterval]
    let miles: Bool
    @ScaledMetric(relativeTo: .caption2) private var width: CGFloat = 31

    var body: some View {
        let longest = max(1, rows.map(\.split.seconds).max() ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            Text("Interval performance").font(.headline)
            Text("Height shows duration. Labels show pace in min/\(RunFormat.unit(miles)).")
                .font(.footnote).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .bottom, spacing: 3) {
                    ForEach(rows) { row in
                        let duration = RunFormat.clock(row.split.seconds)
                        let pace = RunFormat.pace(row.pace, miles: miles)
                        let height = max(1, 108 * row.split.seconds / longest)
                        VStack(spacing: 5) {
                            // Every lazy column reserves the full scale, even when the first effort is short.
                            VStack(spacing: 4) {
                                Text(pace).fontWeight(.bold)
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(RunTheme.color(for: row.stage))
                                    .opacity(row.split.completed ? 1 : 0.4)
                                    .frame(width: width * 0.81, height: height)
                            }
                            .padding(.top, 108 - height)
                            Text(duration)
                        }
                        .frame(minWidth: width)
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(row.label), \(row.split.completed ? "completed" : "partial"), \(duration), \(pace) per \(RunFormat.unit(miles))")
                    }
                }
                .font(.caption2.monospacedDigit())
                .padding(.vertical, 6)
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .background(RunTheme.activeBackground, in: RoundedRectangle(cornerRadius: 22))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary.durationChart")
    }
}

struct IntervalTable: View {
    let rows: [ReportInterval]
    let heart: [Double?]
    let miles: Bool
    @State private var filter = IntervalFilter.all
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let visible = rows.filter { filter.includes($0.stage) }
        VStack(alignment: .leading, spacing: 8) {
            Text("All intervals").font(.headline)
            IntervalPicker(filter: $filter, rows: rows)
            if visible.isEmpty {
                Text("No matching intervals.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                if !size.isAccessibilitySize {
                    columns("Interval", "Time", "Pace/\(RunFormat.unit(miles))", "Dist.")
                        .font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(visible) { row in
                        splitRow(row)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary.breakdown")
    }

    @ViewBuilder private func splitRow(_ row: ReportInterval) -> some View {
        let time = RunFormat.clock(row.split.seconds)
        let pace = RunFormat.pace(row.pace, miles: miles)
        let distance = miles ? RunFormat.distance(row.split.meters, miles: true) :
            (row.split.meters > 0 ? RunFormat.whole(row.split.meters) + " m" : "—")
        let bpm = heart.indices.contains(row.id) ? heart[row.id] : nil
        Divider()
        VStack(alignment: .leading, spacing: 4) {
            if size.isAccessibilitySize {
                Text(row.label).bold()
                Text("\(time) · \(pace) /\(RunFormat.unit(miles)) · \(distance)")
            } else {
                columns(row.label, time, pace, distance)
                    .font(.subheadline.monospacedDigit())
            }
            if !row.split.completed || bpm != nil {
                Text((row.split.completed ? "" : "Partial  ") + (bpm.map { "\(RunFormat.whole($0)) bpm" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.label), \(row.split.completed ? "completed" : "partial"), \(time), \(pace) per \(RunFormat.unit(miles)), \(distance), \(RunFormat.whole(bpm)) bpm")
        .accessibilityIdentifier("summary.split.\(row.id)")
    }

    private func columns(_ label: String, _ time: String, _ pace: String, _ distance: String) -> some View {
        HStack(spacing: 4) {
            Text(label).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
            Text(time).frame(maxWidth: .infinity, alignment: .trailing)
            Text(pace).frame(maxWidth: .infinity, alignment: .trailing)
            Text(distance).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1).minimumScaleFactor(0.72)
    }
}
