import DictioCore
import Foundation

/// The dictionary file and the Rust engine that reads it.
///
/// The app and extension map the bundled file in place. Calls are safe from
/// any thread. Search runs off the main actor, including broad patterns.
final class Lexicon: @unchecked Sendable {
    static let shared = Lexicon()

    private let pack: OpaquePointer

    private init() {
        // The action extension lives in Dictio.app/PlugIns and reads the app's copy.
        var bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "appex" {
            bundle.deleteLastPathComponent()
            bundle.deleteLastPathComponent()
        }
        let file = bundle.appendingPathComponent("en.dictio")
        guard let handle = try? FileHandle(forReadingFrom: file),
              let size = try? handle.seekToEnd(),
              let pack = dictio_open(handle.fileDescriptor, 0, Int(size))
        else { fatalError("The app was built without its dictionary") }
        self.pack = pack
    }

    func suggest(_ query: String, limit: Int = 40) -> Suggestions {
        decode(call(query) { dictio_suggest(pack, $0, $1, limit) }) ?? Suggestions(hits: [], guess: false)
    }

    /// The page for an exact headword. A form such as "went" opens its base
    /// word, unless `stay` asks for the form's own page.
    func page(_ word: String, stay: Bool = false) -> Page? {
        decode(call(word) { dictio_page(pack, $0, $1, stay) })
    }

    /// The headword for text tapped in a definition or selected in another app.
    ///
    /// `maybeStart` says that a capital may only be there because the word opens
    /// a sentence, which is always possible in text from elsewhere.
    func resolve(_ text: String, maybeStart: Bool) -> String? {
        call(text) { dictio_resolve(pack, $0, $1, maybeStart) }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Summaries for known headwords, without those missing from this edition.
    func rows(_ words: [String]) -> [Hit] {
        // An unavailable word imported from a quoted CSV field may itself
        // contain a line break. It cannot be a key in this line-based ABI.
        let keys = words.filter { !$0.contains(where: \.isNewline) }
        return decode(call(keys.joined(separator: "\n")) { dictio_rows(pack, $0, $1) }) ?? []
    }

    @MainActor lazy var edition: Edition = decode(take(dictio_meta(pack))) ?? Edition(edition: "", headwords: 0, forms: 0)

    private func call(_ text: String, _ body: (UnsafePointer<UInt8>?, Int) -> DictioBytes) -> Data? {
        var text = text
        return take(text.withUTF8 { body($0.baseAddress, $0.count) })
    }

    private func take(_ bytes: DictioBytes) -> Data? {
        guard let start = bytes.ptr else { return nil }
        return Data(bytesNoCopy: start, count: bytes.len, deallocator: .custom { _, _ in dictio_free(bytes) })
    }

    private func decode<T: Decodable>(_ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
