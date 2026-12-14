import Foundation
import RunCore
import XCTest
@testable import IntervalRun

final class StravaTests: XCTestCase {
    func testTCXPreservesPauseAndIntervalTimesWithoutPrivateFields() throws {
        let plan = Plan(name: "Private running route", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .easy, trigger: .time(30))
        ], finalRecovery: true)
        var engine = Engine(plan: plan)
        engine.update(elapsed: 60, meters: 200)
        var record = Record(id: UUID(), date: Date(timeIntervalSince1970: 0), engine: engine,
                            heart: [165, 155], averageHeart: 160, energy: 18, samples: [165, 155])
        XCTAssertNil(record.stravaTCX)
        record.engine.update(elapsed: 90, meters: 250)
        record.trace.distances = [.init(elapsed: 10, meters: 30), .init(elapsed: 50, meters: 170)]
        record.trace.pauses = [.init(elapsed: 20, meters: 60, duration: 10),
                               .init(elapsed: 60, meters: 200, duration: 15)]
        record.trace.energyAtSplit = [13, 18]
        let data = try XCTUnwrap(record.stravaTCX)
        XCTAssertTrue(XMLParser(data: data).parse())
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "<Track>").count - 1, 3)
        XCTAssertTrue(text.contains("<TotalTimeSeconds>60.0</TotalTimeSeconds>"))
        XCTAssertTrue(text.contains("<Lap StartTime=\"1970-01-01T00:01:25.000Z\">"))
        XCTAssertTrue(text.contains("<Time>1970-01-01T00:01:55.000Z</Time>"))
        XCTAssertTrue(text.contains("<Calories>5</Calories>"))
        XCTAssertTrue(text.contains("<DistanceMeters>250.0</DistanceMeters>"))
        XCTAssertFalse(text.contains(plan.name))
        XCTAssertFalse(text.contains("HeartRate"))
        XCTAssertFalse(text.contains("Position"))
        record.isSimulated = true
        XCTAssertNil(record.stravaTCX)
    }

    func testCallbackRequiresExactDestinationStateCodeAndScope() throws {
        let state = UUID().uuidString
        let request = StravaAPI.authorizationURL(client: "42", state: state)
        let items = URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems
        let redirect = try XCTUnwrap(items?.first { $0.name == "redirect_uri" }?.value)
        let callback = "\(redirect)?code=example&state=\(state)&scope=read,activity:write"
        XCTAssertEqual(try StravaAPI.code(XCTUnwrap(URL(string: callback)), state: state), "example")
        for bad in [
            callback.replacingOccurrences(of: "localhost", with: "example.invalid"),
            callback.replacingOccurrences(of: state, with: "other"),
            callback.replacingOccurrences(of: "activity:write", with: "activity:read"),
            callback.replacingOccurrences(of: "code=example", with: "code="),
            callback + "&state=another",
            callback + "&error=access_denied"
        ] {
            XCTAssertThrowsError(try StravaAPI.code(XCTUnwrap(URL(string: bad)), state: state))
        }
    }

    func testOptInAndReceiptsSurviveReloadWithoutHistoricalOrSimulatedUploads() throws {
        var engine = Engine(plan: Plan.presets[5])
        let start = Date()
        var record = Record(id: UUID(), date: start, engine: engine, heart: [],
                            averageHeart: nil, energy: nil, samples: [])
        var ledger = StravaSync.Ledger()
        XCTAssertFalse(ledger.shouldSend(record))
        ledger.linked = true
        ledger.automaticSince = start
        XCTAssertFalse(ledger.shouldSend(record))
        engine.update(elapsed: 780, meters: 2_000)
        record.engine = engine
        ledger.automaticSince = nil
        XCTAssertFalse(ledger.shouldSend(record))
        ledger.automaticSince = start.addingTimeInterval(1)
        XCTAssertFalse(ledger.shouldSend(record))
        ledger.automaticSince = start
        record.isSimulated = true
        XCTAssertFalse(ledger.shouldSend(record))
        record.isSimulated = false
        XCTAssertTrue(ledger.shouldSend(record))
        let states: [StravaAPI.Status] = [.queued, .uncertain, .processing(42), .uploaded, .rejected]
        for status in states {
            ledger.statuses[record.id] = status
            var restored = try JSONDecoder().decode(StravaSync.Ledger.self, from: JSONEncoder().encode(ledger))
            XCTAssertEqual(restored.statuses[record.id], status)
            XCTAssertFalse(restored.shouldSend(record))
            restored.remove(id: record.id)
            XCTAssertEqual(restored.statuses[record.id], .removed)
            XCTAssertFalse(restored.shouldSend(record))
        }
        let processing = UUID()
        ledger.statuses = [record.id: .queued, processing: .processing(123)]
        ledger.disconnect()
        XCTAssertFalse(ledger.linked)
        XCTAssertNil(ledger.automaticSince)
        XCTAssertNil(ledger.statuses[record.id])
        XCTAssertEqual(ledger.statuses[processing], .uncertain)
        XCTAssertFalse(ledger.shouldSend(record))
    }

    func testPrivateUploadAndPollUseDifferentVerbsAndLargeIDs() async throws {
        let id = UUID()
        let api = StravaAPI { request in
            XCTAssertEqual(request.url?.host, "www.strava.com")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer example")
            if request.httpMethod == "POST" {
                XCTAssertEqual(request.url?.path, "/api/v3/uploads")
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                XCTAssertTrue(body.contains("name=\"visibility\"\r\n\r\nonly_me"))
                XCTAssertTrue(body.contains("name=\"data_type\"\r\n\r\ntcx"))
                XCTAssertTrue(body.contains("name=\"external_id\"\r\n\r\n\(id)"))
                XCTAssertTrue(body.contains("filename=\"\(id).tcx\""))
                XCTAssertTrue(body.contains("synthetic data"))
                return (Data(#"{"id":5000000000,"activity_id":null,"error":null}"#.utf8), 201)
            }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v3/uploads/5000000000")
            XCTAssertNil(request.httpBody)
            return (Data(#"{"id":5000000000,"activity_id":6000000000,"error":null}"#.utf8), 200)
        }
        let status = try await api.upload(id: id, tcx: Data("synthetic data".utf8), token: "example")
        XCTAssertEqual(status, .processing(5_000_000_000))
        let result = try await api.poll(id: 5_000_000_000, token: "example")
        XCTAssertEqual(result, .uploaded)
    }

    func testRejectedUploadNeverCountsAsProcessed() async throws {
        let api = StravaAPI { _ in
            (Data(#"{"id":1,"activity_id":null,"error":"duplicate"}"#.utf8), 200)
        }
        let result = try await api.poll(id: 1, token: "example")
        XCTAssertEqual(result, .rejected)
    }

    func testRefreshSendsCredentialsInBodyOnlyAndAcceptsRotatedToken() async throws {
        let api = StravaAPI { request in
            XCTAssertEqual(request.url?.absoluteString, "https://www.strava.com/oauth/token")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains("grant_type=refresh_token"))
            XCTAssertTrue(body.contains("refresh_token=stale"))
            XCTAssertTrue(body.contains("client_secret=test%2Bvalue"))
            return (Data(#"{"expires_at":4000000000,"access_token":"new","refresh_token":"rotated"}"#.utf8), 200)
        }
        let result = try await api.tokens(client: "42", secret: "test+value", grant: "stale", refresh: true)
        XCTAssertEqual(result.refresh_token, "rotated")
    }
}
