import XCTest
@testable import NavigatorCore

final class GuidanceTests: XCTestCase {
    /// North entrance to classroom 301: one elevator ride from Floor 1 to Floor 3.
    private func sampleGuidance() throws -> RouteGuidance {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        let route = try XCTUnwrap(planner.route(from: "north-entrance", to: "room-301").successValue)
        return RouteGuidance(route: route, automatic: false)
    }

    func testStartsByConfirmingStartingPoint() throws {
        let guidance = try sampleGuidance()
        XCTAssertEqual(guidance.current.kind, .confirmStart)
        XCTAssertEqual(guidance.current.confirmLabel, "I'm at North entrance (C100B)")
        XCTAssertNil(guidance.previous)
        XCTAssertEqual(guidance.next?.kind, .travel(legIndex: 0))
        XCTAssertEqual(guidance.steps.count, guidance.route.legs.count + 2)
    }

    func testAdvancesOnlyWhenConfirmedAndCanGoBack() throws {
        var guidance = try sampleGuidance()
        guidance.confirmCurrentStep()
        XCTAssertEqual(guidance.current.kind, .travel(legIndex: 0))
        XCTAssertTrue(guidance.current.instruction.contains("inner pair of double doors"))
        XCTAssertEqual(guidance.current.confirmLabel, "I've reached Main hallway C102, north end")
        XCTAssertEqual(guidance.previous?.kind, .confirmStart)

        guidance.goBack()
        XCTAssertEqual(guidance.current.kind, .confirmStart)
        guidance.goBack()  // no-op at the first step
        XCTAssertEqual(guidance.current.kind, .confirmStart)
    }

    func testReachesArrivalAndStops() throws {
        var guidance = try sampleGuidance()
        for _ in 0..<50 { guidance.confirmCurrentStep() }
        XCTAssertTrue(guidance.isFinished)
        XCTAssertEqual(guidance.current.instruction, "You have arrived at Classroom 301.")
        XCTAssertNil(guidance.current.confirmLabel)
        XCTAssertNil(guidance.next)
    }

    func testIntroNamesTheDestination() throws {
        XCTAssertEqual(try sampleGuidance().introText, "Route to Classroom 301.")
    }

    func testDetailsNeverInventLengthForElevators() throws {
        let guidance = try sampleGuidance()
        let ride = try XCTUnwrap(guidance.steps.first { $0.instruction.hasPrefix("Call an elevator") })
        XCTAssertTrue(ride.details.contains("Length not recorded"))
        XCTAssertFalse(ride.spokenText.contains(" m "))

        let corridor = try XCTUnwrap(guidance.steps.first { $0.instruction.hasPrefix("Walk along classroom corridor C302") })
        XCTAssertTrue(corridor.details.contains("Length: about 22 m (estimated from floor plan)"), "\(corridor.details)")
    }

    func testDetailsDoNotMentionStepFreeStatus() throws {
        let guidance = try sampleGuidance()
        let allDetails = guidance.steps.flatMap(\.details).joined(separator: " ")
        XCTAssertFalse(allDetails.localizedCaseInsensitiveContains("step-free"))
    }

    func testSpokenTextOnlyUsesAuthoredContent() throws {
        let guidance = try sampleGuidance()
        let step = guidance.steps[1]
        XCTAssertEqual(step.spokenText, "\(step.instruction) Arrival cue: \(step.arrivalCue!)")
    }
}
