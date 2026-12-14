import Foundation
import RunCore
import SwiftUI

enum RunTheme {
    /// Signature lime green (#CBFA4E) for hard running efforts and primary actions.
    static let lime = Color(red: 0.796, green: 0.980, blue: 0.306)
    /// Signature recovery blue (#76BDFF) for easy jog / recovery intervals.
    static let recovery = Color(red: 0.463, green: 0.741, blue: 1.0)
    /// Neutral grey for walking stages.
    static let walk = Color(red: 0.74, green: 0.76, blue: 0.80)
    /// Warm-up orange.
    static let warmup = Color.orange
    /// Cooldown purple.
    static let cooldown = Color(red: 0.73, green: 0.56, blue: 1.0)
    /// Completed workout green.
    static let completed = Color.green
    /// Near-black active workout backdrop for outdoor contrast and OLED efficiency.
    static let activeBackground = Color(red: 0.03, green: 0.04, blue: 0.036)
    /// Subtle elevated dark surface for Watch and active secondary pills.
    static let darkSurface = Color(white: 0.12)

    static func color(for stage: Stage) -> Color {
        switch stage {
        case .hard: lime
        case .easy: recovery
        case .walk: walk
        case .warmup: warmup
        case .cooldown: cooldown
        }
    }

    private static let presetSymbols = [
        "rectangle.split.3x1",
        "mountain.2",
        "waveform.path",
        "forward",
        "waveform.path.ecg",
        "triangle"
    ]

    private static let watchSymbols = [
        "chart.bar.fill",
        "mountain.2.fill",
        "waveform.path",
        "forward.fill",
        "waveform.path.ecg",
        "triangle.fill"
    ]

    private static let presetHues: [Color] = [
        lime, .orange, .cyan, .green, .purple, .pink
    ]

    static func symbol(for plan: Plan, custom: Bool, watch: Bool = false) -> String {
        if custom { return watch ? "bookmark.fill" : "list.bullet" }
        guard let index = Plan.presets.firstIndex(where: { $0.id == plan.id }) else {
            return watch ? "figure.run" : "list.bullet"
        }
        let pool = watch ? watchSymbols : presetSymbols
        return pool[index % pool.count]
    }

    static func hue(for plan: Plan, custom: Bool) -> Color {
        if custom { return lime }
        guard let index = Plan.presets.firstIndex(where: { $0.id == plan.id }) else {
            return .yellow
        }
        return presetHues[index % presetHues.count]
    }
}

enum RunFormat {
    static let metersPerMile = 1609.344

    static func unit(_ miles: Bool) -> String { miles ? "mi" : "km" }
    static func multiplier(_ miles: Bool) -> Double { miles ? 1.609344 : 1.0 }

    static func clock(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < 1e9 else { return "—" }
        let total = Int(value)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func duration(_ seconds: Int) -> String {
        clock(Double(max(0, seconds)))
    }

    static func summary(_ plan: Plan, miles: Bool) -> String {
        plan.summary { goal(.distance($0), miles: miles) }
    }

    static func goal(_ trigger: Trigger, miles: Bool = false) -> String {
        switch trigger {
        case .time(let seconds):
            return duration(seconds)
        case .distance(let meters):
            guard meters.isFinite, meters >= 0 else { return "—" }
            if miles { return distance(meters, miles: true, showZero: true) }
            return remainingDistanceNumber(meters.rounded(), miles: false) + " " + intervalUnit(meters.rounded(), miles: false)
        case .manual:
            return "Manual"
        }
    }

    static func intervalUnit(_ meters: Double, miles: Bool, spoken: Bool = false) -> String {
        if miles { return spoken ? "miles" : "mi" }
        let value = ceil(meters)
        if value >= 1000 {
            return spoken ? (value == 1000 ? "kilometer" : "kilometers") : "km"
        }
        return spoken ? (value == 1 ? "meter" : "meters") : "m"
    }

    static func remainingDistanceNumber(_ meters: Double, miles: Bool) -> String {
        guard meters.isFinite, meters >= 0 else { return "—" }
        if !miles {
            let value = ceil(meters)
            return value < 1000 ? whole(value) : (value / 1000).formatted(.number.precision(.fractionLength(0...3)))
        }
        // Keep metre-scale precision on the dial all the way to the boundary.
        let thousandths = ceil(meters * 1000 / metersPerMile)
        return (thousandths / 1000).formatted(.number.precision(.fractionLength(3)))
    }

    static func pace(_ secondsPerKm: Double?, miles: Bool) -> String {
        guard let secondsPerKm, secondsPerKm.isFinite, secondsPerKm > 0 else { return "—" }
        return clock((secondsPerKm * multiplier(miles)).rounded())
    }

    static func paceChange(from first: Double, to last: Double, miles: Bool, compareDisplayedValues: Bool = false) -> String {
        let scale = multiplier(miles)
        // Adjacent live bars should agree exactly with their whole-second labels.
        let delta = compareDisplayedValues
            ? (first * scale).rounded() - (last * scale).rounded()
            : ((first - last) * scale).rounded()
        if delta == 0 { return "Same pace" }
        return "\(whole(abs(delta))) sec/\(unit(miles)) \(delta > 0 ? "faster" : "slower")"
    }

    static func distance(_ meters: Double, miles: Bool, showZero: Bool = false) -> String {
        guard meters.isFinite, meters > 0 || showZero else { return "—" }
        let value = max(0, meters) / (miles ? metersPerMile : 1000.0)
        return value.formatted(.number.precision(.fractionLength(2))) + " " + unit(miles)
    }

    static func distanceNumber(_ meters: Double, miles: Bool) -> String {
        guard meters.isFinite, meters > 0 else { return "—" }
        let value = meters / (miles ? metersPerMile : 1000.0)
        return value.formatted(.number.precision(.fractionLength(2)))
    }

    static func whole(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    static func stageTitle(for step: Step) -> String {
        if step.stage == .walk && step.trigger == .manual {
            return "Walk back"
        }
        return step.stage.title
    }
}
