import SwiftUI
import UniformTypeIdentifiers
import RunCore

struct RunExport: Transferable {
    let record: Record

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(filenameExtension: "tcx", conformingTo: .xml) ?? .xml) { item in
            guard let data = item.record.stravaTCX else { throw CocoaError(.fileWriteUnknown) }
            return data
        }
        .suggestedFileName("Interval Run.tcx")
    }
}

extension Record {
    var canExport: Bool {
        !isSimulated && engine.finished && engine.elapsed > 0 && engine.meters > 0 && !engine.results.isEmpty
    }

    /// TCX v2 uses elapsed wall time for track points, active time for lap totals.
    /// Only numeric measurements leave the device. No locations, name or pulse data.
    var stravaTCX: Data? {
        guard canExport else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var paused = 0.0
        func stamp(_ seconds: Double) -> String {
            formatter.string(from: date.addingTimeInterval(seconds + paused))
        }
        func point(_ time: Double, _ distance: Double) -> String {
            "<Trackpoint><Time>\(stamp(time))</Time><DistanceMeters>\(distance)</DistanceMeters></Trackpoint>"
        }
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
        <Activities><Activity Sport="Running"><Id>\(stamp(0))</Id>
        """
        var time = 0.0, distance = 0.0
        var readings = trace.distances[...]
        var pauses = trace.pauses[...]
        var previousEnergy: Double? = 0
        for (index, split) in engine.results.enumerated() where split.seconds > 0 {
            let end = time + split.seconds
            let endDistance = distance + split.meters
            let trigger: String
            switch split.step.trigger {
            case .time: trigger = "Time"
            case .distance: trigger = "Distance"
            case .manual: trigger = "Manual"
            }
            let energyNow = trace.energyAtSplit.indices.contains(index) ? trace.energyAtSplit[index] : nil
            var calories = 0
            if let from = previousEnergy, let to = energyNow, let kcal = UInt16(exactly: to.rounded() - from.rounded()) {
                calories = Int(kcal)
            }
            previousEnergy = energyNow
            let rest = split.step.stage == .easy || split.step.stage == .walk
            while let p = pauses.first, p.elapsed <= time {
                paused += p.duration
                pauses.removeFirst()
            }
            xml += """
            <Lap StartTime="\(stamp(time))"><TotalTimeSeconds>\(split.seconds)</TotalTimeSeconds>
            <DistanceMeters>\(split.meters)</DistanceMeters><Calories>\(calories)</Calories>
            <Intensity>\(rest ? "Resting" : "Active")</Intensity>
            <TriggerMethod>\(split.completed ? trigger : "Manual")</TriggerMethod><Track>
            """
            xml += point(time, distance)
            while true {
                let pause = pauses.first.flatMap { $0.elapsed < end ? $0 : nil }
                let until = pause?.elapsed ?? end
                while let reading = readings.first, reading.elapsed <= until {
                    if reading.elapsed > time && reading.elapsed < until {
                        xml += point(reading.elapsed, reading.meters)
                    }
                    readings.removeFirst()
                }
                xml += point(until, pause?.meters ?? endDistance)
                guard let pause else { break }
                paused += pause.duration
                pauses.removeFirst()
                xml += "</Track><Track>" + point(until, pause.meters)
            }
            xml += "</Track></Lap>"
            time = end
            distance = endDistance
        }
        xml += "</Activity></Activities></TrainingCenterDatabase>"
        return Data(xml.utf8)
    }
}
