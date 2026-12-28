import Foundation
import UniformTypeIdentifiers

/// User-safe error summaries with no filesystem paths or word contents.
enum LibraryDiagnostics {
    static func message(for error: Error, context: String) -> String {
        if let posix = error as? POSIXError {
            return posixMessage(posix.code.rawValue, context: context)
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return posixMessage(Int32(nsError.code), context: context)
        }
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return "\(context): permission denied."
            case NSFileWriteOutOfSpaceError:
                return "\(context): not enough storage space."
            case NSFileWriteVolumeReadOnlyError:
                return "\(context): storage is read-only."
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return "\(context): file was not found."
            case NSFileReadCorruptFileError:
                return "\(context): file data is damaged."
            case NSFileReadInapplicableStringEncodingError:
                return "\(context): text encoding is not supported."
            default:
                break
            }
        }
        return "\(context): storage error (code \(nsError.code))."
    }

    static func posixMessage(_ code: Int32, context: String) -> String {
        switch code {
        case EACCES, EPERM:
            return "\(context): permission denied."
        case ENOSPC, EDQUOT:
            return "\(context): not enough storage space."
        case EROFS:
            return "\(context): storage is read-only."
        case EISDIR, ENOTDIR:
            return "\(context): unexpected file layout."
        case ENOENT:
            return "\(context): file was not found."
        case ELOOP:
            return "\(context): unsupported link."
        case ENOMEM:
            return "\(context): not enough memory."
        case EIO:
            return "\(context): storage I/O error."
        default:
            return "\(context): storage error (\(code))."
        }
    }
}

enum SavedImportKind: Equatable, Sendable {
    case csv
    case plainText

    static func detect(url: URL) -> SavedImportKind {
        let ext = url.pathExtension.lowercased()
        if ext == "csv" { return .csv }
        if ext == "txt" || ext == "text" { return .plainText }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .commaSeparatedText) { return .csv }
            if type.conforms(to: .plainText) { return .plainText }
        }
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            if type.conforms(to: .commaSeparatedText) { return .csv }
        }
        return .plainText
    }
}

enum SavedImportError: LocalizedError, Equatable, Sendable {
    case fileTooLarge(limitBytes: Int)
    case tooManyEntries(limit: Int)
    case notRegularFile
    case readFailed(String)
    case invalidEncoding
    case containsNullByte
    case wordTooLong
    case emptyFile
    case invalidHeader
    case invalidColumnCount(row: Int, expected: Int, actual: Int)
    case emptyWord(row: Int)
    case malformedCSV(line: Int)
    case unclosedQuote(line: Int)
    case storageUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let limitBytes):
            let megabytes = max(1, limitBytes / (1024 * 1024))
            return "This file is larger than the \(megabytes) MB import limit."
        case .tooManyEntries(let limit):
            return "This file has more than \(limit.formatted()) entries."
        case .notRegularFile:
            return "Choose a local CSV or plain text file."
        case .readFailed(let message):
            return message
        case .invalidEncoding:
            return "This file isn't valid UTF-8 text."
        case .containsNullByte:
            return "This file contains unsupported binary data."
        case .wordTooLong:
            return "Choose a list with words or phrases of at most 512 characters each."
        case .emptyFile:
            return "This file doesn't contain any words to import."
        case .invalidHeader:
            return "CSV imports must use the Dictio header: word, part of speech, meaning, source."
        case .invalidColumnCount(let row, let expected, let actual):
            return "Row \(row) has \(actual) columns; expected \(expected)."
        case .emptyWord(let row):
            return "Row \(row) is missing a word."
        case .malformedCSV(let line):
            return "Invalid CSV formatting on line \(line)."
        case .unclosedQuote(let line):
            return "Unclosed quoted field starting on line \(line)."
        case .storageUnavailable(let message):
            return message
        }
    }
}

struct SavedImportReport: Equatable, Sendable {
    /// Total valid entries parsed from the file (including duplicates).
    var totalEntries: Int
    /// New words appended behind the existing saved list.
    var added: Int
    /// Entries that were already present in Saved.
    var alreadySaved: Int
    /// Repeated entries inside the import file after their first occurrence.
    var duplicateInFile: Int
    /// Newly added words not found in this dictionary edition.
    var unavailable: Int

    var summary: String {
        var parts = [added == 1 ? "Added 1 word." : "Added \(added.formatted()) words."]
        if alreadySaved > 0 {
            parts.append("\(alreadySaved.formatted()) already saved.")
        }
        if duplicateInFile > 0 {
            parts.append(duplicateInFile == 1 ? "1 duplicate in file." : "\(duplicateInFile.formatted()) duplicates in file.")
        }
        if unavailable > 0 {
            parts.append("\(unavailable.formatted()) not in this edition.")
        }
        return parts.joined(separator: " ")
    }
}

enum LibraryFormat {
    static let maxImportBytes = 16 * 1024 * 1024
    static let maxImportEntries = 50_000
    static let csvHeaderColumns = ["word", "part of speech", "meaning", "source"]
    static let csvHeader = "word,part of speech,meaning,source"

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let quoteByte: UInt8 = 0x22
    private static let commaByte: UInt8 = 0x2C
    private static let crByte: UInt8 = 0x0D
    private static let lfByte: UInt8 = 0x0A
    private static let nullByte: UInt8 = 0x00

    static func quoteCSVField(_ value: String) -> String {
        if value.contains("\"") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return "\"\(value)\""
    }

    /// Formats Dictio's RFC 4180 CSV export with attribution metadata.
    static func makeCSV(
        words: [String],
        metadata: (String) -> (pos: String, gloss: String, source: String)
    ) -> String {
        var output = String()
        output.reserveCapacity(csvHeader.utf8.count + 2 + words.count * 96)
        output.append(csvHeader)
        output.append("\r\n")
        for word in words {
            let info = metadata(word)
            appendQuotedField(word, to: &output)
            output.append(",")
            appendQuotedField(info.pos, to: &output)
            output.append(",")
            appendQuotedField(info.gloss, to: &output)
            output.append(",")
            appendQuotedField(info.source, to: &output)
            output.append("\r\n")
        }
        return output
    }

    private static func appendQuotedField(_ value: String, to output: inout String) {
        output.append("\"")
        if value.utf8.contains(quoteByte) {
            for char in value {
                if char == "\"" {
                    output.append("\"\"")
                } else {
                    output.append(char)
                }
            }
        } else {
            output.append(value)
        }
        output.append("\"")
    }

    static func readImport(
        from url: URL, kind: SavedImportKind? = nil, maxBytes: Int = maxImportBytes
    ) throws(SavedImportError) -> (Data, SavedImportKind) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let detected = kind ?? SavedImportKind.detect(url: url)
        return (try readRegularFile(from: url, maxBytes: maxBytes), detected)
    }

    /// Reads a local regular file up to `maxBytes`, handling security-scoped URLs cleanly.
    static func readBoundedData(from url: URL, maxBytes: Int = maxImportBytes) throws(SavedImportError) -> Data {
        try readImport(from: url, maxBytes: maxBytes).0
    }

    private static func readRegularFile(from url: URL, maxBytes: Int) throws(SavedImportError) -> Data {
        let path = url.path
        let fd = path.withCString { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else {
            throw .readFailed(LibraryDiagnostics.posixMessage(errno, context: "Could not read file"))
        }
        defer { _ = Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            throw .readFailed(LibraryDiagnostics.posixMessage(errno, context: "Could not inspect file"))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw .notRegularFile
        }
        if info.st_size > Int64(maxBytes) {
            throw .fileTooLarge(limitBytes: maxBytes)
        }

        var data = Data()
        if info.st_size > 0 {
            data.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if count > 0 {
                if data.count + count > maxBytes {
                    throw .fileTooLarge(limitBytes: maxBytes)
                }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw .readFailed(LibraryDiagnostics.posixMessage(errno, context: "Could not read file"))
            }
        }
        return data
    }

    static func parseImport(
        data: Data,
        kind: SavedImportKind,
        maxBytes: Int = maxImportBytes,
        maxEntries: Int = maxImportEntries
    ) throws(SavedImportError) -> [String] {
        guard data.count <= maxBytes else {
            throw .fileTooLarge(limitBytes: maxBytes)
        }
        guard !data.isEmpty else {
            throw .emptyFile
        }
        if data.contains(nullByte) {
            throw .containsNullByte
        }
        let body: Data
        if data.count >= 3, data.prefix(3).elementsEqual(utf8BOM) {
            body = data.dropFirst(3)
        } else {
            body = data
        }
        guard !body.isEmpty else {
            throw .emptyFile
        }

        switch kind {
        case .csv:
            return try parseDictioCSV(body, maxEntries: maxEntries)
        case .plainText:
            return try parsePlainText(body, maxEntries: maxEntries)
        }
    }

    /// Computes which imported words are appended behind `existing` in exact file order.
    static func planImport(
        parsed: [String],
        existing: [String]
    ) -> (newWords: [String], alreadySaved: Int, duplicateInFile: Int) {
        let existingSet = Set(existing)
        var seenNew = Set<String>()
        var newWords: [String] = []
        var alreadySaved = 0
        var duplicateInFile = 0

        for word in parsed {
            if existingSet.contains(word) {
                alreadySaved += 1
            } else if seenNew.insert(word).inserted {
                newWords.append(word)
            } else {
                duplicateInFile += 1
            }
        }
        return (newWords, alreadySaved, duplicateInFile)
    }

    // MARK: - Plain text

    private static func parsePlainText(_ data: Data, maxEntries: Int) throws(SavedImportError) -> [String] {
        var words: [String] = []
        var error: SavedImportError?

        data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            var i = 0
            var lineStart = 0

            func processLine(_ start: Int, _ end: Int) -> Bool {
                guard end > start else { return true }
                guard let line = String(bytes: UnsafeBufferPointer(start: bytes + start, count: end - start), encoding: .utf8) else {
                    error = .invalidEncoding
                    return false
                }
                if line.allSatisfy(\.isWhitespace) { return true }
                if words.count >= maxEntries {
                    error = .tooManyEntries(limit: maxEntries)
                    return false
                }
                guard line.utf16.count <= 512 else {
                    error = .wordTooLong
                    return false
                }
                words.append(line)
                return true
            }

            while i < count {
                let byte = bytes[i]
                if byte == crByte {
                    if !processLine(lineStart, i) { return }
                    i += (i + 1 < count && bytes[i + 1] == lfByte) ? 2 : 1
                    lineStart = i
                } else if byte == lfByte {
                    if !processLine(lineStart, i) { return }
                    i += 1
                    lineStart = i
                } else {
                    i += 1
                }
            }
            if lineStart < count {
                _ = processLine(lineStart, count)
            }
        }

        if let error { throw error }
        guard !words.isEmpty else { throw .emptyFile }
        return words
    }

    // MARK: - Dictio RFC 4180 CSV

    private static func parseDictioCSV(_ data: Data, maxEntries: Int) throws(SavedImportError) -> [String] {
        var words: [String] = []
        var failure: SavedImportError?

        data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            var i = 0
            var line = 1
            var headerColumns: [String] = []
            var parsedHeader = false
            var dataRowNumber = 0
            var fieldBuffer: [UInt8] = []
            fieldBuffer.reserveCapacity(128)

            func decodeField(_ sliceStart: Int, _ sliceEnd: Int, buffered: Bool) -> String? {
                if buffered {
                    return String(bytes: fieldBuffer, encoding: .utf8)
                }
                return String(bytes: UnsafeBufferPointer(start: bytes + sliceStart, count: sliceEnd - sliceStart), encoding: .utf8)
            }

            func consumeNewline() -> Bool {
                if i >= count { return false }
                if bytes[i] == crByte {
                    i += (i + 1 < count && bytes[i + 1] == lfByte) ? 2 : 1
                    line += 1
                    return true
                }
                if bytes[i] == lfByte {
                    i += 1
                    line += 1
                    return true
                }
                return false
            }

            while i < count {
                // Skip completely empty lines after the header (e.g. trailing blank lines).
                if parsedHeader && (bytes[i] == crByte || bytes[i] == lfByte) {
                    _ = consumeNewline()
                    continue
                }

                var colIndex = 0
                var rowWord: String?
                if !parsedHeader { headerColumns.removeAll(keepingCapacity: true) }

                while true {
                    let fieldStart = i
                    let decoded: String?
                    if i < count && bytes[i] == quoteByte {
                        let quoteLine = line
                        i += 1
                        fieldBuffer.removeAll(keepingCapacity: true)
                        var closed = false
                        while i < count {
                            let byte = bytes[i]
                            if byte == quoteByte {
                                if i + 1 < count && bytes[i + 1] == quoteByte {
                                    fieldBuffer.append(quoteByte)
                                    i += 2
                                } else {
                                    i += 1
                                    closed = true
                                    break
                                }
                            } else {
                                if byte == crByte {
                                    fieldBuffer.append(crByte)
                                    if i + 1 < count && bytes[i + 1] == lfByte {
                                        fieldBuffer.append(lfByte)
                                        i += 2
                                    } else {
                                        i += 1
                                    }
                                    line += 1
                                } else if byte == lfByte {
                                    fieldBuffer.append(lfByte)
                                    i += 1
                                    line += 1
                                } else {
                                    fieldBuffer.append(byte)
                                    i += 1
                                }
                            }
                        }
                        guard closed else {
                            failure = .unclosedQuote(line: quoteLine)
                            return
                        }
                        decoded = decodeField(fieldStart, i, buffered: true)
                    } else {
                        while i < count {
                            let byte = bytes[i]
                            if byte == commaByte || byte == crByte || byte == lfByte {
                                break
                            }
                            if byte == quoteByte {
                                failure = .malformedCSV(line: line)
                                return
                            }
                            i += 1
                        }
                        decoded = decodeField(fieldStart, i, buffered: false)
                    }

                    guard let value = decoded else {
                        failure = .invalidEncoding
                        return
                    }

                    if !parsedHeader {
                        guard colIndex < csvHeaderColumns.count else {
                            failure = .invalidHeader
                            return
                        }
                        headerColumns.append(value)
                    } else if colIndex == 0 {
                        rowWord = value
                    }
                    colIndex += 1

                    if i < count && bytes[i] == commaByte {
                        i += 1
                        continue
                    } else if i >= count || consumeNewline() {
                        break
                    } else {
                        failure = .malformedCSV(line: line)
                        return
                    }
                }

                if !parsedHeader {
                    guard headerColumns == csvHeaderColumns else {
                        failure = .invalidHeader
                        return
                    }
                    parsedHeader = true
                } else {
                    dataRowNumber += 1
                    guard colIndex == csvHeaderColumns.count else {
                        failure = .invalidColumnCount(row: dataRowNumber, expected: csvHeaderColumns.count, actual: colIndex)
                        return
                    }
                    guard let word = rowWord, !word.allSatisfy(\.isWhitespace) else {
                        failure = .emptyWord(row: dataRowNumber)
                        return
                    }
                    if words.count >= maxEntries {
                        failure = .tooManyEntries(limit: maxEntries)
                        return
                    }
                    guard word.utf16.count <= 512 else {
                        failure = .wordTooLong
                        return
                    }
                    words.append(word)
                }
            }

            if !parsedHeader {
                failure = .invalidHeader
            }
        }

        if let failure { throw failure }
        return words
    }
}
