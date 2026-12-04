import XCTest
@testable import NavigatorCore

final class VoiceCommandTests: XCTestCase {
    private func parser() throws -> VoiceRouteParser {
        VoiceRouteParser(map: try TestSupport.campusMap())
    }

    func testFromAndTo() throws {
        let p = try parser()
        XCTAssertEqual(p.command(from: "From room 202 to Floor 3 restroom"), .route(startID: "room-202", destinationID: "restrooms-3"))
        XCTAssertEqual(p.command(from: "from classroom 203 to the floor three restroom"), .route(startID: "room-203", destinationID: "restrooms-3"))
        XCTAssertEqual(p.command(from: "I'm at room 203, take me to the restroom on the 3rd floor"),
                       .route(startID: "room-203", destinationID: "restrooms-3"))
        XCTAssertEqual(p.command(from: "Room 203 to third floor bathroom"), .route(startID: "room-203", destinationID: "restrooms-3"))
        XCTAssertEqual(p.command(from: "Go to Floor 3 restroom from room 202"), .route(startID: "room-202", destinationID: "restrooms-3"))
    }

    func testOnlyOneEnd() throws {
        let p = try parser()
        XCTAssertEqual(p.command(from: "Floor 3 restroom"), .route(startID: nil, destinationID: "restrooms-3"))
        XCTAssertEqual(p.command(from: "Take me to classroom 301"), .route(startID: nil, destinationID: "room-301"))
        XCTAssertEqual(p.command(from: "I'm at the north entrance"), .route(startID: "north-entrance", destinationID: nil))
    }

    func testOtherPlaces() throws {
        let p = try parser()
        XCTAssertEqual(p.command(from: "from the east entrance to classroom 205"), .route(startID: "east-entrance", destinationID: "room-205"))
        XCTAssertEqual(p.command(from: "to classroom 301 a"), .route(startID: nil, destinationID: "room-301a"))
        XCTAssertEqual(p.command(from: "to lounge 201"), .route(startID: nil, destinationID: "lounge-201"))
        XCTAssertEqual(p.command(from: "to the restroom on floor 2"), .route(startID: nil, destinationID: "restrooms-2"))
        XCTAssertEqual(p.command(from: "to restroom 307"), .route(startID: nil, destinationID: "restrooms-3"))
    }

    func testARoomNumberBeatsAFloorRestroom() throws {
        // "room 203" must never be read as a restroom or another room.
        XCTAssertEqual(try parser().command(from: "from room 203"), .route(startID: "room-203", destinationID: nil))
    }

    func testYesAndNo() throws {
        let p = try parser()
        XCTAssertEqual(p.command(from: "Yes"), .yes)
        XCTAssertEqual(p.command(from: "yeah that's right"), .yes)
        XCTAssertEqual(p.command(from: "No"), .no)
        XCTAssertEqual(p.command(from: "nope, wrong"), .no)
        XCTAssertEqual(p.command(from: "hmm"), .none)
        XCTAssertEqual(p.command(from: ""), .none)
    }

    func testVagueRequestsAreNotGuessed() throws {
        // Which restroom? There's one on every floor.
        XCTAssertEqual(try parser().command(from: "take me to the restroom"), .none)
    }

    func testConfirmationSentence() throws {
        let p = try parser()
        XCTAssertEqual(p.confirmation(startID: "room-202", destinationID: "restrooms-3"),
                       ["The route is set from", "Classroom 202, Floor 2,", "to Floor 3 restroom.", "Say yes to start."])
        XCTAssertEqual(p.confirmation(startID: nil, destinationID: "room-301"),
                       ["The route is set from", "your current location,", "to Classroom 301, Floor 3.", "Say yes to start."])
        XCTAssertEqual(p.confirmation(startID: "elevators-2", destinationID: "restrooms-3")[1], "Elevators E201 and E202, Floor 2,")
    }

    func testDemoConfirmationsAreRecorded() throws {
        let p = try parser()
        for start in ["room-202", "room-203"] {
            for phrase in p.confirmation(startID: start, destinationID: "restrooms-3") {
                XCTAssertTrue(SpokenPhrases.recordedConfirmations.contains(phrase), phrase)
            }
        }
    }
}
