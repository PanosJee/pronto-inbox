import Foundation
import ProntoModels

/// Incremental wire framing; JSON and UTF-8 only need to be decoded once a
/// complete event arrives. An unfinished event at EOF is never dispatched.
nonisolated struct SSEParser {
    private enum MalformedEvent: Error {
        case missingOrInvalidID
        case missingOrInvalidName
        case nonIncreasingID
    }

    private let byteLimit: Int
    private let decoder = ProntoJSON.decoder()
    private var line: [UInt8] = []
    private var data = Data()
    private var sawData = false
    private var firstLine = true
    private var skipLF = false
    private var name: ProntoSSEEvent.Name?
    private var id: UInt64?
    private var lastID: UInt64?

    init(byteLimit: Int = 4 * 1024 * 1024) {
        self.byteLimit = byteLimit
    }

    mutating func append(_ byte: UInt8) throws -> ProntoSSEEvent? {
        if skipLF {
            skipLF = false
            if byte == 10 { return nil }
        }
        if byte == 13 || byte == 10 {
            skipLF = byte == 13
            defer { line.removeAll(keepingCapacity: true) }
            return try endLine()
        }
        guard line.count < byteLimit else { throw ProntoClientError.streamLimitExceeded }
        line.append(byte)
        return nil
    }

    private mutating func endLine() throws -> ProntoSSEEvent? {
        var field = line[...]
        if firstLine {
            firstLine = false
            if field.starts(with: [0xEF, 0xBB, 0xBF]) { field = field.dropFirst(3) }
        }
        if field.isEmpty { return try endEvent() }
        if field.first == 58 { return nil } // comment

        let colon = field.firstIndex(of: 58) ?? field.endIndex
        var value = colon == field.endIndex ? field.suffix(0) : field[field.index(after: colon)...]
        if value.first == 32 { value = value.dropFirst() }
        let key = field[..<colon]
        if key.elementsEqual("data".utf8) {
            let separatorLength = sawData ? 1 : 0
            guard value.count <= byteLimit - data.count - separatorLength else {
                throw ProntoClientError.streamLimitExceeded
            }
            if sawData { data.append(10) }
            data.append(contentsOf: value)
            sawData = true
        } else if key.elementsEqual("id".utf8) {
            id = value.count <= 20 && value.allSatisfy({ (48...57).contains($0) })
                ? UInt64(String(decoding: value, as: UTF8.self)) : nil
        } else if key.elementsEqual("event".utf8) {
            name = value.count <= 32
                ? ProntoSSEEvent.Name(rawValue: String(decoding: value, as: UTF8.self)) : nil
        }
        return nil
    }

    private mutating func endEvent() throws -> ProntoSSEEvent? {
        defer {
            name = nil
            id = nil
            data.removeAll(keepingCapacity: true)
            sawData = false
        }
        guard sawData else { return nil }
        do {
            guard let id, id > 0 else { throw MalformedEvent.missingOrInvalidID }
            guard let name else { throw MalformedEvent.missingOrInvalidName }
            if let lastID, id <= lastID { throw MalformedEvent.nonIncreasingID }
            let event = try ProntoSSEEvent(id: id, name: name, data: data, decoder: decoder)
            lastID = id
            return event
        } catch { throw ProntoClientError.decodingError(underlying: error) }
    }
}
