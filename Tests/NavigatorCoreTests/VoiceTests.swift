import XCTest
@testable import NavigatorCore

final class SpokenPhrasesTests: XCTestCase {
    func testIntroIsSpokenAsItsOwnPhrase() throws {
        let map = try TestSupport.campusMap()
        let route = try RoutePlanner(map: map).route(from: "north-entrance", to: "room-301").get()
        XCTAssertEqual(RouteGuidance(route: route).introText, "Route to Classroom 301.")
    }

    func testCatalogHasEverythingSpokenOnARoute() throws {
        let map = try TestSupport.campusMap()
        let catalog = Set(SpokenPhrases.all(in: map))
        let route = try RoutePlanner(map: map).route(from: "north-entrance", to: "room-301").get()
        let guidance = RouteGuidance(route: route)

        XCTAssertTrue(catalog.contains(guidance.introText))
        for step in guidance.steps {
            XCTAssertTrue(catalog.contains(step.spokenText), "Missing: \(step.spokenText)")
        }
        XCTAssertTrue(catalog.contains("Start at North entrance (C100B). Arrival cue: A short vestibule between two pairs of double doors."))
        XCTAssertTrue(catalog.contains("You have arrived at Classroom 301."))
    }

    func testFixedMessagesAreSeparateFromRoutePhrases() throws {
        let map = try TestSupport.campusMap()
        XCTAssertTrue(Set(SpokenPhrases.fixed()).isDisjoint(with: SpokenPhrases.routePhrases(in: map)))
        XCTAssertEqual(Set(SpokenPhrases.all(in: map)),
                       Set(SpokenPhrases.fixed()).union(SpokenPhrases.routePhrases(in: map)))
    }

    func testCatalogCoversEveryStartAndDestinationPair() throws {
        let map = try TestSupport.campusMap()
        let catalog = Set(SpokenPhrases.all(in: map))
        let planner = RoutePlanner(map: map)
        var routes = 0
        for start in map.startLandmarks {
            for destination in map.destinationLandmarks where destination.id != start.id {
                guard case .success(let route) = planner.route(from: start.id, to: destination.id) else { continue }
                routes += 1
                let guidance = RouteGuidance(route: route)
                XCTAssertTrue(catalog.isSuperset(of: [guidance.introText] + guidance.steps.map(\.spokenText)),
                              "\(start.id) → \(destination.id)")
            }
        }
        XCTAssertGreaterThan(routes, 0)
    }

    func testCatalogHasFixedMessages() throws {
        let catalog = Set(SpokenPhrases.all(in: try TestSupport.campusMap()))
        XCTAssertTrue(catalog.contains(SpokenPhrases.voiceTest))
        XCTAssertTrue(catalog.contains(SpokenPhrases.depthReadingsUnavailable))
        XCTAssertTrue(catalog.contains(SpokenPhrases.depthReadingsRestored))
        XCTAssertTrue(catalog.contains("Camera is on. Anchor will warn you about obstacles in your path."))
    }

    /// Readings start at 0.1 m, and an alert can repeat up to the largest alert distance
    /// (2 m) plus the 0.25 m hysteresis.
    func testEveryDistanceAnAlertCanSpeakIsInCatalog() throws {
        let catalog = Set(SpokenPhrases.all(in: try TestSupport.campusMap()))
        for millimeters in 100...2250 {
            let phrase = SpokenPhrases.proximityWarning(atMeters: Double(millimeters) / 1000)
            XCTAssertTrue(catalog.contains(phrase), "Missing: \(phrase)")
        }
    }

    func testWarningWordingAndBackUp() {
        XCTAssertEqual(SpokenPhrases.proximityWarning(atMeters: 1.2), "Warning, object 1.2 meters away.")
        XCTAssertEqual(SpokenPhrases.proximityWarning(atMeters: 0.56), "Warning, object 0.6 meters away.")
        XCTAssertEqual(SpokenPhrases.proximityWarning(atMeters: 0.54), "Warning, object 0.5 meters away. Back up.")
        XCTAssertEqual(SpokenPhrases.proximityWarning(atMeters: 0.3), "Warning, object 0.3 meters away. Back up.")
        // The words and the number never disagree at the rounding edge.
        for millimeters in 100...2250 {
            let distance = Double(millimeters) / 1000
            let phrase = SpokenPhrases.proximityWarning(atMeters: distance)
            let spoken = Double(phrase.split(separator: " ")[2])!
            XCTAssertEqual(phrase.hasSuffix("Back up."), spoken <= ProximityAlertPolicy.backUpDistance, phrase)
        }
    }

    func testCatalogIsSortedWithoutDuplicatesOrBlanks() throws {
        let phrases = SpokenPhrases.all(in: try TestSupport.campusMap())
        XCTAssertEqual(phrases, Array(Set(phrases)).sorted())
        XCTAssertFalse(phrases.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    func testPublicEntryPointMatchesCatalog() throws {
        XCTAssertEqual(try SpokenPhrases.all(mapJSON: TestSupport.campusMapData()),
                       SpokenPhrases.all(in: try TestSupport.campusMap()))
    }
}

final class VoiceClipManifestTests: XCTestCase {
    private let voice = VoiceClipManifest.Voice(
        provider: "ElevenLabs", voiceID: "voice", name: "Test", modelID: "model",
        stability: 0.6, similarityBoost: 0.75, style: 0, useSpeakerBoost: true, seed: 1)

    func testRoundTrip() throws {
        let manifest = VoiceClipManifest(voice: voice, clips: ["Hello.": "anchor-voice-1.mp3"])
        XCTAssertEqual(try VoiceClipManifest.decode(manifest.encoded()), manifest)
    }

    func testRejectsUnknownFormatVersion() throws {
        var manifest = VoiceClipManifest(voice: voice)
        manifest.formatVersion = 99
        XCTAssertThrowsError(try VoiceClipManifest.decode(manifest.encoded())) { error in
            XCTAssertEqual(error as? VoiceClipManifest.ManifestError, .unsupportedFormatVersion(99))
        }
    }

    func testMissingListsPhrasesWithoutClips() {
        let manifest = VoiceClipManifest(voice: voice, clips: ["A.": "a.mp3"])
        XCTAssertEqual(manifest.missing(from: ["A.", "B."]), ["B."])
        XCTAssertEqual(manifest.fileName(for: "A."), "a.mp3")
    }

    /// The recorded voice must cover every fixed message (voice test, nearby alerts, floor
    /// and depth problems): those are said most often and must always sound the same. Route
    /// phrases change with the map; any without a clip are spoken by the iPhone voice.
    /// If this fails, run `swift run anchor-voice-clips`.
    func testBundledClipsCoverFixedMessagesAndNothingStale() throws {
        let directory = TestSupport.repositoryFile("UBAccessNavigator/Resources/Voice")
        let manifestURL = directory.appendingPathComponent("\(VoiceClipManifest.resourceName).json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw XCTSkip("No voice clips yet. Record them with: swift run anchor-voice-clips")
        }
        let manifest = try VoiceClipManifest.decode(Data(contentsOf: manifestURL))
        let phrases = SpokenPhrases.all(in: try TestSupport.campusMap())

        XCTAssertEqual(manifest.missing(from: SpokenPhrases.fixed()), [], "Run: swift run anchor-voice-clips")
        XCTAssertTrue(Set(manifest.clips.keys).isSubset(of: Set(phrases)),
                      "The manifest has clips for phrases the app no longer says. Run: swift run anchor-voice-clips --prune")

        for file in Set(manifest.clips.values) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(file).path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            XCTAssertGreaterThan(size, 1_000, "\(file) is missing or empty")
        }
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".mp3") }
        XCTAssertEqual(Set(onDisk), Set(manifest.clips.values), "Voice folder has clips the manifest doesn't use")
    }
}
