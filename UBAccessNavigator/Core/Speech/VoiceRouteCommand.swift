import Foundation

// Choosing a route by voice on the Routes tab: "From Classroom 203 to Floor 3 restroom."
//
// The app listens with the microphone (Services/VoiceCommandService.swift) and hands each
// thing it heard to `VoiceRouteParser`, which works out the starting point and the
// destination, or a yes or no to "The route is set from … Say yes to start."
// Plain Swift, so the matching is unit-tested with sample sentences.

/// What a spoken sentence asks for.
enum VoiceCommand: Equatable {
    /// A starting point, a destination, or both (nil = not said).
    case route(startID: String?, destinationID: String?)
    case yes
    case no
    /// Nothing Anchor understood.
    case none
}

struct VoiceRouteParser {
    let map: CampusMap

    /// A place, as it can be spoken.
    private struct SpokenPlace {
        var id: String
        /// Codes and numbers in its name: "203", "301a", "c101", "e201".
        var numbers: Set<String>
        /// Its words, simplified ("restrooms" → "restroom", "classroom" → "room").
        var words: Set<String>
        var level: Int
    }

    /// What a stretch of a sentence mentions.
    private struct Heard {
        var numbers: Set<String> = []
        var words: Set<String> = []
        var floor: Int?
    }

    init(map: CampusMap) {
        self.map = map
    }

    // MARK: Parsing

    /// What `transcript` asks for.
    func command(from transcript: String) -> VoiceCommand {
        let tokens = Self.tokens(transcript)
        guard !tokens.isEmpty else { return .none }

        // Split the sentence at "from" / "I'm at" (the start) and "to" (the destination).
        var start: [String] = [], destination: [String] = [], unassigned: [String] = []
        var current = 0  // 0 unassigned, 1 start, 2 destination
        for (i, token) in tokens.enumerated() {
            let previous = i > 0 ? tokens[i - 1] : ""
            if token == "from" || (token == "at" && ["im", "am", "starting", "start", "currently"].contains(previous)) {
                current = 1
                continue
            }
            if token == "to" || token == "toward" || token == "towards" {
                current = 2
                continue
            }
            switch current {
            case 1: start.append(token)
            case 2: destination.append(token)
            default: unassigned.append(token)
            }
        }
        if destination.isEmpty, !unassigned.isEmpty {
            destination = unassigned  // "Floor 3 restroom." or "Floor 3 restroom from room 202."
        } else if start.isEmpty, !unassigned.isEmpty {
            start = unassigned  // "Room 202 to Floor 3 restroom."
        }

        let startID = start.isEmpty ? nil : bestPlace(for: start, among: map.startLandmarks)
        let destinationID = destination.isEmpty ? nil : bestPlace(for: destination, among: map.destinationLandmarks)
        if startID != nil || destinationID != nil {
            return .route(startID: startID, destinationID: destinationID)
        }

        let words = Set(tokens)
        if !words.isDisjoint(with: ["no", "nope", "wrong", "cancel", "change", "incorrect"]) { return .no }
        if !words.isDisjoint(with: ["yes", "yeah", "yep", "yup", "correct", "right", "sure", "confirm", "ok", "okay", "start", "go"]) {
            return .yes
        }
        return .none
    }

    /// The best-matching place, if any matches well enough.
    private func bestPlace(for tokens: [String], among landmarks: [Landmark]) -> String? {
        let heard = Self.heard(tokens)
        var best: (id: String, score: Int)?
        for landmark in landmarks {
            let place = spoken(landmark)
            let score = Self.score(place, heard)
            if score >= 4, best == nil || score > best!.score {
                best = (place.id, score)
            }
        }
        return best?.id
    }

    /// How well a place matches what was heard. A matching room number counts most; a
    /// different room number or a different floor counts against.
    private static func score(_ place: SpokenPlace, _ heard: Heard) -> Int {
        var score = 0
        let numberMatches = place.numbers.intersection(heard.numbers).count
        score += 6 * numberMatches
        if numberMatches == 0, !heard.numbers.isEmpty { score -= 6 }
        score += 2 * place.words.intersection(heard.words).count
        if let floor = heard.floor { score += floor == place.level ? 3 : -4 }
        return score
    }

    private func spoken(_ landmark: Landmark) -> SpokenPlace {
        let heard = Self.heard(Self.tokens(landmark.name))
        var numbers = heard.numbers
        // The restrooms still answer to their room numbers.
        if landmark.id == "restrooms-3" { numbers.formUnion(["307", "308"]) }
        return SpokenPlace(id: landmark.id, numbers: numbers, words: heard.words,
                           level: map.floor(withID: landmark.floorID)?.level ?? 0)
    }

    // MARK: Words

    private static let ignored: Set<String> = ["the", "a", "an", "and", "of", "please", "i", "im", "am", "want",
                                               "go", "going", "take", "me", "get", "need", "is", "on", "in", "end",
                                               "start", "middle", "route", "set", "my", "um", "uh", "like"]
    private static let synonyms: [String: String] = [
        "restrooms": "restroom", "bathroom": "restroom", "bathrooms": "restroom", "toilet": "restroom",
        "toilets": "restroom", "washroom": "restroom",
        "classroom": "room", "class": "room", "classrooms": "room",
        "elevators": "elevator", "lift": "elevator",
        "entrance": "entrance", "entry": "entrance", "door": "entrance", "doors": "entrance",
        "stairway": "stair", "stairwell": "stair", "stairs": "stair",
    ]
    private static let numberWords: [String: String] = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
        "first": "1", "second": "2", "third": "3", "1st": "1", "2nd": "2", "3rd": "3",
    ]

    /// Lowercased words with punctuation removed ("I'm" → "im", "301-A" → "301", "a").
    static func tokens(_ text: String) -> [String] {
        let cleaned = text.lowercased()
            .filter { $0 != "'" && $0 != "\u{2019}" }  // "I'm" → "im"
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(cleaned).split(separator: " ").map(String.init)
    }

    /// The numbers, words and floor in a stretch of words.
    private static func heard(_ tokens: [String]) -> Heard {
        var heard = Heard()
        var i = 0
        let t = tokens.map { numberWords[$0] ?? $0 }
        while i < t.count {
            let token = t[i]
            let next = i + 1 < t.count ? t[i + 1] : ""
            let previous = i > 0 ? t[i - 1] : ""
            // "floor 3", "3rd floor", "floor three"
            if token == "floor" || token == "level" {
                if let n = Int(next) { heard.floor = n; i += 2; continue }
                if let n = Int(previous), heard.floor == nil { heard.floor = n }
                i += 1
                continue
            }
            if Int(token) != nil, next == "floor" || next == "level" {
                heard.floor = Int(token)
                i += 2
                continue
            }
            if token.contains(where: \.isNumber) {
                // "301 a" → "301a"; "c 101" → "c101"
                if next.count == 1, next.first!.isLetter, ["a", "b", "c", "d"].contains(next) {
                    heard.numbers.insert(token + next)
                    i += 2
                    continue
                }
                heard.numbers.insert(token)
                if previous.count == 1, previous.first!.isLetter { heard.numbers.insert(previous + token) }
                i += 1
                continue
            }
            if !ignored.contains(token), token.count > 1 {
                heard.words.insert(synonyms[token] ?? token)
            }
            i += 1
        }
        return heard
    }

    // MARK: Confirming

    /// What Anchor says once a route is chosen, as phrases so recorded clips can be used:
    /// ["The route is set from", "Classroom 203, Floor 2,", "to Floor 3 restroom.", "Say yes to start."]
    func confirmation(startID: String?, destinationID: String) -> [String] {
        let start = startID.flatMap(map.landmark(withID:)).map { "\(spokenName($0))," } ?? "your current location,"
        let destination = map.landmark(withID: destinationID).map { "to \(spokenName($0))." } ?? "to your destination."
        return [SpokenPhrases.routeIsSetFrom, start, destination, SpokenPhrases.sayYesToStart]
    }

    /// The name, with its floor added unless the name already says it.
    private func spokenName(_ landmark: Landmark) -> String {
        guard !landmark.name.lowercased().contains("floor"),
              let floor = map.floor(withID: landmark.floorID) else { return landmark.name }
        return "\(landmark.name), \(floor.name)"
    }
}

extension SpokenPhrases {
    static let routeIsSetFrom = "The route is set from"
    static let sayYesToStart = "Say yes to start."
    static let sayWhereFromAndTo = "Okay. Say where you're starting from and where you're going."
    static let sayWhereTo = "Where are you going?"

    /// The confirmation phrases recorded in the Anchor voice, for the demo routes from
    /// Classrooms 202 and 203 to the Floor 3 restroom.
    static let recordedConfirmations = [
        routeIsSetFrom, "Classroom 202, Floor 2,", "Classroom 203, Floor 2,", "to Floor 3 restroom.", sayYesToStart,
        sayWhereFromAndTo, sayWhereTo,
    ]
}
