import SwiftUI
import RunCore

/// A short time axis with faster paces higher up, shared by both live displays.
struct LivePaceChart: View {
    let pace: LivePace
    let tint: Color
    let miles: Bool
    var miniature = false

    var body: some View {
        Canvas { context, size in
            let radius: CGFloat = miniature ? 2 : 4
            let plot = CGRect(origin: .zero, size: size).insetBy(dx: radius, dy: radius)
            guard plot.width > 0, plot.height > 0 else { return }

            var guides = Path()
            for y in [plot.minY, plot.midY, plot.maxY] {
                guides.move(to: CGPoint(x: plot.minX, y: y))
                guides.addLine(to: CGPoint(x: plot.maxX, y: y))
            }
            context.stroke(guides, with: .color(.white.opacity(0.18)),
                           style: StrokeStyle(lineWidth: 0.7, dash: [3, 4]))

            let values = pace.points.map(\.secondsPerKm)
            guard let fastest = values.min(), let slowest = values.max(),
                  let last = pace.points.last else { return }
            // Keep small fluctuations small even on a very steady effort.
            let center = (slowest + fastest) / 2
            let spread = max(20, slowest - fastest)
            let seconds = max(5, pace.span)
            func position(_ point: LivePace.Point) -> CGPoint {
                CGPoint(x: plot.maxX - plot.width * (last.elapsed - point.elapsed) / seconds,
                        y: plot.midY + plot.height * (point.secondsPerKm - center) / spread)
            }
            let positions = pace.points.map(position)
            guard let start = positions.first, let end = positions.last else { return }
            var line = Path()
            line.addLines(positions)
            if !miniature {
                var area = line
                area.addLine(to: CGPoint(x: end.x, y: size.height))
                area.addLine(to: CGPoint(x: start.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.28), tint.opacity(0)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(line, with: .color(tint),
                           style: StrokeStyle(lineWidth: miniature ? 1.7 : 2.5, lineCap: .round, lineJoin: .round))
            let dot = CGRect(x: end.x - radius, y: end.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: dot), with: .color(tint))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pace progression")
        .accessibilityValue(description)
        .accessibilityIdentifier("live.paceChart")
    }

    private var description: String {
        guard let first = pace.points.first, let current = pace.current, pace.points.count > 1 else {
            return "Waiting for more readings"
        }
        let unit = miles ? "mile" : "kilometer"
        return "Last \(Int(pace.span.rounded())) seconds, from \(RunFormat.pace(first.secondsPerKm, miles: miles)) to \(RunFormat.pace(current, miles: miles)) per \(unit). " +
            RunFormat.paceChange(from: first.secondsPerKm, to: current, miles: miles)
    }
}
