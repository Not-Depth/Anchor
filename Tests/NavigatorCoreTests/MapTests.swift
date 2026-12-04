import XCTest
@testable import NavigatorCore

final class MapTests: XCTestCase {
    func testCampusMapLoadsWithoutValidationErrors() throws {
        let map = try TestSupport.campusMap()
        XCTAssertEqual(MapValidator.validate(map), [])
        XCTAssertEqual(map.floors.map(\.level), [1, 2, 3])
        XCTAssertGreaterThanOrEqual(map.landmarks.count, 40)
    }

    func testDavisHallIsLabeledAsUncheckedFloorPlanData() throws {
        let map = try TestSupport.campusMap()
        XCTAssertEqual(map.dataStatus, .floorPlanUnverified)
        XCTAssertFalse(map.isFictional)
        XCTAssertTrue(map.name.contains("Davis Hall"))
        XCTAssertTrue(map.disclaimer.contains("floor plans"))
        XCTAssertTrue(map.disclaimer.contains("not yet checked on site"))
        XCTAssertEqual(map.dataStatus.lengthNote, "estimated from floor plan")
        for connection in map.connections {
            // Nothing from a 2014 drawing may claim to be checked, simulated or currently open.
            XCTAssertEqual(connection.verification.status, .unverified, connection.id)
            XCTAssertTrue(connection.verification.source.contains("floor plan"), connection.id)
            XCTAssertEqual(connection.availability, .unknown, connection.id)
        }
    }

    func testMapCoversPublicAreasOnFloorsOneToThree() throws {
        let map = try TestSupport.campusMap()
        let ids = Set(map.landmarks.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: [
            "north-entrance", "east-entrance", "room-101", "lounge-c101",
            "room-202", "room-203", "room-204", "room-205", "lounge-201",
            "room-301", "room-301a", "room-301b", "room-301c", "lounge-300",
        ]))
        for floor in map.floors {
            let here = map.landmarks.filter { $0.floorID == floor.id }
            XCTAssertTrue(here.contains { $0.kind == .elevatorLobby }, "\(floor.name) elevators")
            XCTAssertTrue(here.contains { $0.name.lowercased().contains("restroom") }, "\(floor.name) restrooms")
            XCTAssertGreaterThanOrEqual(here.filter { $0.kind == .stairLanding }.count, 3, "\(floor.name) stairs")
        }
        XCTAssertEqual(map.landmarks.filter { $0.kind == .entrance }.count, 2)
    }

    func testOnlyStairsAndElevatorsChangeFloor() throws {
        let map = try TestSupport.campusMap()
        for connection in map.connections {
            let from = try XCTUnwrap(map.landmark(withID: connection.from))
            let to = try XCTUnwrap(map.landmark(withID: connection.to))
            if from.floorID != to.floorID {
                XCTAssertTrue([.stairs, .elevator].contains(connection.type), connection.id)
                XCTAssertNil(connection.lengthMeters, "\(connection.id): floor changes have no measured length")
            } else {
                XCTAssertFalse([.stairs, .elevator].contains(connection.type), connection.id)
            }
        }
    }

    func testEstimatedLengthsArePlausible() throws {
        let map = try TestSupport.campusMap()
        for connection in map.connections {
            guard let length = connection.lengthMeters else { continue }
            XCTAssertEqual(length, length.rounded(), connection.id)
            XCTAssertTrue((1...70).contains(length), "\(connection.id): \(length) m")
        }
    }

    func testRoomsCannotBePassedThroughButOpenAreasCan() throws {
        XCTAssertFalse(LandmarkKind.room.allowsPassingThrough)
        XCTAssertTrue(LandmarkKind.openArea.allowsPassingThrough)
        let map = try TestSupport.campusMap()
        XCTAssertEqual(map.landmark(withID: "room-101")?.kind, .room)
        XCTAssertEqual(map.landmark(withID: "lounge-c101")?.kind, .openArea)
    }

    func testMapHasNoWheelchairOnlyFields() throws {
        let json = String(decoding: try TestSupport.campusMapData(), as: UTF8.self)
        XCTAssertFalse(json.contains("stepFree"))
        XCTAssertFalse(json.localizedCaseInsensitiveContains("step-free"))
    }

    func testValidatorRejectsSimulatedDataInARealBuildingsMap() {
        var map = TestSupport.map(landmarks: [TestSupport.landmark("a"), TestSupport.landmark("b")],
                                  connections: [TestSupport.connection("c", "a", "b")])
        map.dataStatus = .floorPlanUnverified
        XCTAssertTrue(MapValidator.validate(map).contains { $0.message.contains("simulated data inside a non-fictional map") })
    }

    func testValidatorRejectsVerifiedClaimsInFictionalMap() {
        var connection = TestSupport.connection("c", "a", "b")
        connection.verification = Verification(status: .verified, source: "x", checkedOn: "2026-11-01", checkedBy: "J")
        let map = TestSupport.map(landmarks: [TestSupport.landmark("a"), TestSupport.landmark("b")],
                                  connections: [connection])
        XCTAssertTrue(MapValidator.validate(map).contains { $0.message.contains("fictional map but claims") })
    }

    func testValidatorRequiresReverseInstructionForBidirectional() {
        var connection = TestSupport.connection("c", "a", "b")
        connection.instructions.reverse = nil
        let map = TestSupport.map(landmarks: [TestSupport.landmark("a"), TestSupport.landmark("b")],
                                  connections: [connection])
        XCTAssertTrue(MapValidator.validate(map).contains { $0.message.contains("no reverse instruction") })
    }

    func testValidatorRejectsUnknownLandmarkAndMissingCost() {
        let connection = TestSupport.connection("c", "a", "missing", length: nil, cost: nil)
        let map = TestSupport.map(landmarks: [TestSupport.landmark("a")], connections: [connection])
        let messages = MapValidator.validate(map).map(\.message)
        XCTAssertTrue(messages.contains { $0.contains("unknown landmark 'missing'") })
        XCTAssertTrue(messages.contains { $0.contains("needs lengthMeters or routingCost") })
    }

    func testLoadingInvalidJSONGivesReadableError() {
        let data = Data(#"{"schemaVersion": 1}"#.utf8)
        XCTAssertThrowsError(try CampusMap.load(from: data)) { error in
            guard case MapLoadError.decodingFailed(let message) = error else {
                return XCTFail("Expected decodingFailed, got \(error)")
            }
            XCTAssertTrue(message.contains("missing key"))
        }
    }
}
