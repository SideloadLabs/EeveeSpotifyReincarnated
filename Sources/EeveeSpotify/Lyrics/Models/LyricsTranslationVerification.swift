import Foundation

/// The gate every source-supplied translation passes through before it is adopted into a `LyricsDto` (and
/// from there into the response's `alternatives`.
enum LyricsTranslationVerification {
    static func verified(
        _ translation: LyricsTranslationDto?,
        originalLines: [String]
    ) -> LyricsTranslationDto? {
        guard let translation else {
            return nil
        }

        let trimmedOriginals = originalLines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let trimmedTranslation = translation.lines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if trimmedTranslation.count == trimmedOriginals.count,
           zip(trimmedTranslation, trimmedOriginals).allSatisfy({ $0 == $1 }) {
            writeDebugLog("[Lyrics] Dropped a translation identical to the original lyrics (language: \(translation.languageCode))")
            return nil
        }

        if let originalLanguage = NSLinguisticTagger.dominantLanguage(
            for: originalLines.joined(separator: "\n")
        ) {
            let translationLanguage = translation.languageCode
                .lowercased()
                .split(separator: "-")
                .first
                .map(String.init) ?? translation.languageCode.lowercased()

            if translationLanguage == originalLanguage.lowercased() {
                writeDebugLog("[Lyrics] Dropped a translation in the lyrics' own language (\(translation.languageCode))")
                return nil
            }
        }

        return translation
    }
}
