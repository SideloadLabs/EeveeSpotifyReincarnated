import Foundation

/// Recording identity for lyrics storage: the answer to "these two Spotify track IDs are the same song", and
/// the title/artist fingerprint the match verification's title check is built on.
enum LyricsIdentity {
    static func isrcKey(_ isrc: String) -> String {
        "isrc:\(isrc)"
    }

    static func trackKey(_ trackId: String) -> String {
        "track:\(trackId)"
    }

    static func isIsrcKey(_ key: String) -> Bool {
        key.hasPrefix("isrc:")
    }

    static func isFingerprintKey(_ key: String) -> Bool {
        key.hasPrefix("meta:")
    }

    static func isrc(fromKey key: String) -> String? {
        guard isIsrcKey(key) else { return nil }
        return String(key.dropFirst("isrc:".count))
    }

    /// The canonical form of an ISRC for keying: uppercased, with every non-alphanumeric character removed
    /// (the display form "US-RC1-23-45678" carries hyphens.
    static func normalizedIsrc(_ isrc: String?) -> String? {
        guard let isrc else { return nil }
        let normalized = isrc.uppercased().filter { $0.isLetter || $0.isNumber }
        guard normalized.count == 12 else { return nil }
        return normalized
    }

    /// The `meta:` fingerprint for a title/artist pair, or nil when either side normalizes to nothing (an
    /// empty side would make unrelated songs collide on the non-empty one).
    static func fingerprintKey(title: String, artist: String) -> String? {
        let titleComponent = fingerprintComponent(title)
        let artistComponent = fingerprintComponent(artist)

        guard !titleComponent.isEmpty, !artistComponent.isEmpty else { return nil }

        return "meta:\(titleComponent)|\(artistComponent)"
    }

    /// Normalizes one side of the fingerprint. The base form matches the search normalization used elsewhere
    /// (`normalizedForMatch`: bracketed suffixes and "- ..." tails stripped, lowercased.
    static func fingerprintComponent(_ value: String) -> String {
        var featSuffix = ""

        // Only a whole word: "Left Behind" credits nobody.
        if let markerRange = value.range(
            of: "(?<![\\p{L}\\p{M}\\p{N}])(?:feat\\.|feat |featuring |ft\\.|ft )",
            options: [.regularExpression, .caseInsensitive]
        ) {
            var tail = value[markerRange.upperBound...]
            if let close = tail.firstIndex(where: { $0 == ")" || $0 == "]" }) {
                tail = tail[..<close]
            }

            let names = normalizedWords(String(tail))
            if !names.isEmpty {
                featSuffix = " feat \(names)"
            }
        }

        return normalizedWords(value.strippedTrackTitle) + featSuffix
    }

    private static func normalizedWords(_ value: String) -> String {
        words(value).joined(separator: " ")
    }

    /// Lowercased words without apostrophes. Accents are removed from Latin letters
    /// only, so "Déjà Vu" is "Deja Vu" but a Japanese "ば" is not a "は".
    static func words(_ value: String) -> [String] {
        (value.applyingTransform(StringTransform("Latin-ASCII"), reverse: false) ?? value)
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2018}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\u{00B4}", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
