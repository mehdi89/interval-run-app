import Foundation
import RunCore

enum ActivityFiles {
    static let header = "start_utc,lap,stage,seconds,metres,completed"
    static let invalid = TrainingIssue("Use Interval Run split CSV or running TCX with a start time, active seconds and distance for each lap.")

    static func csv(_ records: [Record]) -> Data {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var rows = [header]
        for run in records where !run.isSimulated && run.engine.finished && run.engine.elapsed > 0 {
            let start = clock.string(from: run.date)
            for (i, lap) in run.engine.results.enumerated() {
                rows.append("\(start),\(i + 1),\(lap.step.stage.rawValue),\(lap.seconds),\(lap.meters),\(lap.completed)")
            }
        }
        return Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
    }

    static func readCSV(_ data: Data) throws -> [Record] {
        guard data.count <= 16_000_000, let text = String(data: data, encoding: .utf8) else { throw invalid }
        let rows = text.split(whereSeparator: \.isNewline)
        guard rows.first == Substring(header), (2...100001).contains(rows.count) else { throw invalid }
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var records = [Record]()
        var start = ""
        var laps = [Split]()
        func appendRun() throws {
            guard let date = clock.date(from: start) else { throw invalid }
            records.append(try record(date, laps, name: "CSV run"))
        }
        for row in rows.dropFirst() {
            let columns = row.split(separator: ",", omittingEmptySubsequences: false)
            guard columns.count == 6 else { throw invalid }
            if start != columns[0] {
                if !laps.isEmpty { try appendRun() }
                laps.removeAll(keepingCapacity: true)
                start = String(columns[0])
            }
            guard Int(columns[1]) == laps.count + 1, let stage = Stage(rawValue: String(columns[2])),
                  let seconds = Double(columns[3]), let metres = Double(columns[4]),
                  let completed = Bool(String(columns[5])), laps.count < Engine.maxSplits else { throw invalid }
            laps.append(Split(step: Step(stage: stage, trigger: .manual), seconds: seconds, meters: metres, completed: completed))
        }
        try appendRun()
        return records
    }

    static func record(_ date: Date, _ laps: [Split], name: String) throws -> Record {
        guard date.safeTrainingDate, date <= Date().addingTimeInterval(300),
              let engine = Engine.activity(name: name, laps: laps) else { throw invalid }
        var record = Record(id: UUID(), date: date, engine: engine, heart: Array(repeating: nil, count: laps.count),
                            averageHeart: nil, energy: nil, samples: [])
        record.imported = true
        return record
    }

    static func readTCX(_ data: Data) throws -> [Record] {
        guard data.count <= 16_000_000, let xml = String(data: data, encoding: .utf8),
              !xml.utf8.contains(0), !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw invalid }
        let reader = TCXReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), !reader.records.isEmpty else { throw invalid }
        return reader.records
    }
}

/// Accept lap totals only. Track gaps preserve pauses. Never ingest location or pulse.
private final class TCXReader: NSObject, XMLParserDelegate {
    var records = [Record]()
    private var path: [String] = []
    private var text = ""
    private var start: Date?
    private var laps = [Split]()
    private var seconds: Double?
    private var metres: Double?
    private var stage: Stage = .hard
    private var trace = RunTrace()
    private var firstInTrack = false
    private var firstInLap = false
    private var lapStart: Date?
    private var totalSeconds = 0.0
    private var totalMetres = 0.0
    private var pointTime: Date?
    private var pointDistance: Double?
    private var lastPoint: Date?
    private var lastDistance: Double?
    private var paused = 0.0
    private let simple = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()
    private func date(_ value: String) -> Date? { fractional.date(from: value) ?? simple.date(from: value) }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard path.count < 32 else { parser.abortParsing(); return }
        path.append(name)
        text = ""
        if name == "Activity" {
            guard attributes["Sport"] == "Running", path.dropLast().last == "Activities" else { parser.abortParsing(); return }
            start = nil
            laps = []
            trace = RunTrace()
            lastPoint = nil
            lastDistance = nil
            paused = 0
            totalSeconds = 0
            totalMetres = 0
        } else if name == "Lap" {
            firstInLap = true
            lapStart = attributes["StartTime"].flatMap(date)
            if start == nil { start = lapStart }
            seconds = nil
            metres = nil
            stage = .hard
        } else if name == "Track" {
            firstInTrack = true
        } else if name == "Trackpoint" {
            pointTime = nil
            pointDistance = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.utf8.count > 4096 { parser.abortParsing() } else { text.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard path.popLast() == name else { parser.abortParsing(); return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (path.last, name) {
        case ("Activity", "Id"): start = date(value)
        case ("Lap", "TotalTimeSeconds"): seconds = Double(value)
        case ("Lap", "DistanceMeters"): metres = Double(value)
        case ("Lap", "Intensity"): stage = value == "Resting" ? .easy : .hard
        case ("Trackpoint", "DistanceMeters"): pointDistance = Double(value)
        case ("Trackpoint", "Time"): pointTime = date(value)
        case ("Track", "Trackpoint"):
            // A new lap normally starts a new track, even during continuous running.
            // Preserve a boundary pause only when both samples mark the exact stationary split.
            if firstInTrack, let point = pointTime, let metres = pointDistance,
               let lastPoint, let start, let lastDistance, lastDistance == metres {
                let gap = point.timeIntervalSince(lastPoint)
                let active = lastPoint.timeIntervalSince(start) - paused
                let boundary = lapStart == point && abs(active - totalSeconds) <= 0.001 && abs(metres - totalMetres) <= 0.001
                if (!firstInLap || boundary), gap > 0.01, active >= 0, metres.isFinite, metres >= 0 {
                    trace.pauses.append(.init(elapsed: boundary ? totalSeconds : active, meters: metres, duration: gap))
                    paused += gap
                }
            }
            firstInLap = false
            firstInTrack = false
            lastPoint = pointTime
            lastDistance = pointDistance
        case ("Activity", "Lap"):
            guard let seconds, let metres, laps.count < Engine.maxSplits else { parser.abortParsing(); return }
            totalSeconds += seconds
            totalMetres += metres
            laps.append(Split(step: Step(stage: stage, trigger: .manual), seconds: seconds, meters: metres, completed: true))
        case ("Activities", "Activity"):
            guard let start, var run = try? ActivityFiles.record(start, laps, name: "TCX run"),
                  trace.pauses.allSatisfy({ $0.elapsed <= run.engine.elapsed + 0.001 &&
                      $0.meters <= run.engine.meters && $0.duration <= 86400 }) else { parser.abortParsing(); return }
            trace.pauses = trace.pauses.map { .init(elapsed: min($0.elapsed, run.engine.elapsed), meters: $0.meters, duration: $0.duration) }
            run.trace = trace
            records.append(run)
        default: break
        }
    }
}
