import Foundation

/// Schema-independent inspection and surgery on the raw official
/// lyrics payload (device report 2026-12-08).
///
/// Eevee's protobuf schema (`Lyrics.pb.swift`) is a minimal
/// reconstruction: `LyricsData` field 1 is typed as the Bool
/// `timeSynchronized`, but on the wire it is Spotify's syncType
/// enum (0 = unsynced, 1 = lineSynced, **2 = syllableSynced**), and
/// a line's syllables (field 3) and end time (field 4) are outside
/// the schema entirely. Two consequences, both measured on device:
///
/// - Re-serializing a parsed syllableSynced payload rewrites
///   syncType 2 → 1 (a Bool encodes as 1), degrading word sync to
///   line sync even in the F1 pass-through when Eevee's colors are
///   applied.
/// - The cascade's completeness judgment, which can only see the
///   schema, cannot tell a syllableSynced payload from a lineSynced
///   one, so nothing stopped the merge path from rebuilding (and
///   thereby stripping) a payload that carried word sync.
///
/// The helpers here read the wire format directly — field numbers
/// and varints only, no schema — so delivery can detect "this
/// payload carries data Eevee must not drop" and can apply the
/// color rewrite by splicing the colors submessage into the raw
/// bytes, leaving every other byte (syncType, syllables, fields
/// Spotify adds later) exactly as Spotify sent it.
enum OfficialPayloadWire {
    private struct Field {
        var number: Int
        var wireType: Int
        /// The field's complete raw bytes (tag + value).
        var raw: Data
        /// The value bytes for length-delimited fields.
        var payload: Data?
        var varintValue: UInt64?
    }

    private static func readVarint(_ data: Data, _ index: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < data.count {
            let byte = data[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    /// Splits a message's top level into fields. Returns nil on any
    /// malformed input — callers treat that as "cannot inspect",
    /// never as "empty".
    private static func fields(of data: Data) -> [Field]? {
        var result: [Field] = []
        var index = 0
        while index < data.count {
            let start = index
            guard let tag = readVarint(data, &index) else { return nil }
            let number = Int(tag >> 3)
            let wireType = Int(tag & 7)
            guard number > 0 else { return nil }
            var payload: Data?
            var varintValue: UInt64?
            switch wireType {
            case 0:
                guard let value = readVarint(data, &index) else { return nil }
                varintValue = value
            case 1:
                guard index + 8 <= data.count else { return nil }
                index += 8
            case 2:
                guard let length = readVarint(data, &index),
                      index + Int(length) <= data.count else { return nil }
                payload = data.subdata(in: index..<(index + Int(length)))
                index += Int(length)
            case 5:
                guard index + 4 <= data.count else { return nil }
                index += 4
            default:
                return nil
            }
            result.append(Field(
                number: number, wireType: wireType,
                raw: data.subdata(in: start..<index),
                payload: payload, varintValue: varintValue
            ))
        }
        return result
    }

    private static func dataField(in buffer: Data) -> Field? {
        fields(of: buffer)?.first { $0.number == 1 && $0.wireType == 2 }
    }

    /// Spotify's syncType for the payload (0 unsynced, 1 lineSynced,
    /// 2 syllableSynced), read from `LyricsData` field 1 on the
    /// wire. Nil when the payload cannot be inspected.
    static func syncType(in buffer: Data) -> Int? {
        guard let data = dataField(in: buffer), let payload = data.payload,
              let inner = fields(of: payload) else { return nil }
        return inner.first { $0.number == 1 && $0.wireType == 0 }
            .flatMap { $0.varintValue.map(Int.init) }
    }

    /// Whether any line in the payload carries syllables (line
    /// field 3 with content) — the wire-level proof that the
    /// official response has word sync Eevee's schema cannot see,
    /// and therefore must pass through undegraded.
    static func hasSyllables(in buffer: Data) -> Bool {
        guard let data = dataField(in: buffer), let payload = data.payload,
              let inner = fields(of: payload) else { return false }
        for lineField in inner where lineField.number == 2 && lineField.wireType == 2 {
            guard let linePayload = lineField.payload,
                  let line = fields(of: linePayload) else { continue }
            if line.contains(where: { $0.number == 3 && ($0.payload?.isEmpty == false) }) {
                return true
            }
        }
        return false
    }

    /// The payload with its root colors field (field 2) replaced by
    /// `colorsData` (or appended when the payload has none). Every
    /// other field's bytes are copied verbatim, so out-of-schema
    /// content survives the color rewrite exactly. Returns the
    /// original buffer when it cannot be parsed.
    static func splicingColors(_ buffer: Data, colorsData: Data) -> Data {
        guard let top = fields(of: buffer) else { return buffer }
        var out = Data()
        var replaced = false
        for field in top {
            if field.number == 2 && field.wireType == 2 && !replaced {
                out.append(contentsOf: [0x12])
                appendVarint(UInt64(colorsData.count), to: &out)
                out.append(colorsData)
                replaced = true
            } else {
                out.append(field.raw)
            }
        }
        if !replaced {
            out.append(contentsOf: [0x12])
            appendVarint(UInt64(colorsData.count), to: &out)
            out.append(colorsData)
        }
        return out
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        while true {
            let byte = UInt8(value & 0x7F)
            value >>= 7
            if value == 0 {
                data.append(byte)
                return
            }
            data.append(byte | 0x80)
        }
    }
}
