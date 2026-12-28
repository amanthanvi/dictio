import AppIntents
import Foundation

/// Only the text supplied by the shortcut is read. A shortcut never opens a
/// page, guesses at a spelling, or adds its input to the user's history.
struct DefineWord: AppIntent {
    static let title: LocalizedStringResource = "Define a word"
    static let description = IntentDescription("Return a word or phrase’s first meaning from Dictio’s offline dictionary.")
    static let isDiscoverable = true

    @Parameter(title: "Word or phrase") var word: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let answer = Self.definition(word) else { throw LookupError.missing }
        return .result(value: answer)
    }

    static func definition(_ input: String) -> String? {
        guard let exact = SelectedLookup.resolveExact(input),
              let hit = Lexicon.shared.rows([exact]).first, !hit.gloss.isEmpty else { return nil }
        return hit.pos.isEmpty ? hit.gloss : "\(hit.pos) — \(hit.gloss)"
    }

    private enum LookupError: LocalizedError {
        case missing
        var errorDescription: String? { "No entry found. Check the spelling or select a shorter phrase." }
    }
}
