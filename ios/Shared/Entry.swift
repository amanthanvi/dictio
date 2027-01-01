import Foundation

struct Edition: Decodable {
    var edition: String
    var headwords: Int
    var forms: Int
}

struct Suggestions: Decodable, Equatable {
    var hits: [Hit]
    /// The leading answer is a suggested correction.
    var guess: Bool
}

struct Hit: Decodable, Equatable, Identifiable {
    var word: String
    var pos: String
    var gloss: String
    /// Redirects to a base word. A resolved form has its relation in pos.
    var form: Bool
    var ipa: String?
    var id: String { word }
}

struct Page: Decodable, Sendable {
    var word: String
    /// Set when a form such as "went" led here.
    var via: Via?
    var entry: Entry
    /// Words that differ only in capitals or accents, as "Polish" does from "polish".
    var lookalikes: [String]
    var before: [String]
    var after: [String]

    /// The spelling to save and remember. A form that stands for one meaning
    /// keeps its own, so "résumé" reopens at the noun. "went" is kept as "go".
    var libraryWord: String {
        if let via, via.focused == true { via.word } else { word }
    }
}

struct Via: Decodable {
    var word: String
    var see: [BaseWord]
    /// The form also has meanings of its own, though not everyday ones.
    var own: Bool
    /// The page opens at the one meaning this form stands for. Left out otherwise.
    var focused: Bool?
}

/// A base word and the relation to it: "go", "simple past of go".
struct BaseWord: Decodable, Hashable {
    var word: String
    var text: String

    init(from decoder: Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        word = try pair.decode(String.self)
        text = try pair.decode(String.self)
    }
}

struct Entry: Decodable {
    var also: [BaseWord]
    var ipa: [Pronunciation]
    /// One per origin, so that "bank" (money) and "bank" (river) stay apart.
    var words: [Homograph]
    var thesaurus: [Related]
}

struct Pronunciation: Decodable, Hashable {
    var region: String
    var text: String
}

struct Homograph: Decodable {
    var origin: String
    var parts: [Part]
}

struct Part: Decodable {
    var pos: String
    var forms: [String]
    var ipa: [Pronunciation]
    var senses: [Sense]
    var groups: [Related]
}

struct Sense: Decodable, Sendable {
    var label: String
    var gloss: String
    var to: String
    var examples: [String]
    var similar: [String]
    var opposite: [String]
    var sub: [Sense]
    /// Starts folded away under "more meanings".
    var more: Bool

    var folded: Int { more ? 1 : sub.reduce(0) { $0 + $1.folded } }
}

struct Related: Decodable {
    var pos: String
    var gloss: String
    var similar: [String]
    var opposite: [String]
}

/// The file leaves out empty fields. Swift prefers these over the standard
/// versions when it synthesises the decoders above.
extension KeyedDecodingContainer {
    func decode<T: Decodable>(_ type: [T].Type, forKey key: Key) throws -> [T] {
        try decodeIfPresent(type, forKey: key) ?? []
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        try decodeIfPresent(type, forKey: key) ?? ""
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
        try decodeIfPresent(type, forKey: key) ?? false
    }
}
