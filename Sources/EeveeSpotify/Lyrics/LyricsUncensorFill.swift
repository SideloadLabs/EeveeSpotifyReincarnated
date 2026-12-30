import Foundation

/// Fills in words that the SpicyLyrics API's upstream provider censors (rendered as a run of asterisks, e.g.
/// Genius's lyrics database is licensed/community full
/// text, not run through a profanity filter the way chat moderation or speech-to-text services are — they're
/// very likely to carry the actual word SpicyLyrics' specific upstream censors.
struct LyricsUncensorFill {
    /// A run of 3+ asterisks, optionally adjacent to punctuation — the form a fully-censored word takes (as
    /// opposed to a partial self-censor like "f**k" or "sh*t", which we deliberately leave alone.
    private static let fullCensorPattern = try! NSRegularExpression(pattern: #"\b\*{3,}\b"#)

    /// Returns a new array of line texts with censored tokens filled in where a confident match was found,
    /// otherwise unchanged.
    final class CandidateCache {
        private var fetched: [[String]]?

        func candidates(query: LyricsSearchQuery, options: LyricsOptions) -> [[String]] {
            if let fetched { return fetched }
            let fallbackSources: [LyricsRepository] = [
                LrclibLyricsRepository.shared,
                GeniusLyricsRepository.shared,
                LrcRedLyricsRepository.shared,
            ]
            var collected: [[String]] = []
            for source in fallbackSources {
                if let fallbackLines = try? source.getLyrics(query, options: options).lines.map(\.content),
                   !fallbackLines.isEmpty {
                    collected.append(fallbackLines)
                }
            }
            fetched = collected
            return collected
        }
    }

    static func fill(
        lines: [String],
        query: LyricsSearchQuery,
        options: LyricsOptions,
        cache: CandidateCache? = nil
    ) -> [String] {
        guard lines.contains(where: { containsFullCensor($0) }) else {
            return lines // nothing to do — avoid fallback network calls entirely
        }

        if let cache {
            var result = lines
            for fallbackLines in cache.candidates(query: query, options: options) {
                result = attemptFill(censored: result, candidate: fallbackLines)
                if !result.contains(where: { containsFullCensor($0) }) { break }
            }
            return result
        }

        let fallbackSources: [LyricsRepository] = [
            LrclibLyricsRepository.shared,
            GeniusLyricsRepository.shared,
            LrcRedLyricsRepository.shared,
        ]

        var result = lines
        for source in fallbackSources {
            guard let fallbackLines = try? source.getLyrics(query, options: options).lines.map(\.content),
                  !fallbackLines.isEmpty else { continue }

            result = attemptFill(censored: result, candidate: fallbackLines)

            if !result.contains(where: { containsFullCensor($0) }) {
                break // fully resolved, no need to try further sources
            }
        }
        return result
    }

    private static func containsFullCensor(_ line: String) -> Bool {
        fullCensorPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// Matches censored lines to candidate lines by word count (a cheap, reasonably reliable signal — a
    /// censored line and its real counterpart have the same number of words.
    private static func attemptFill(censored: [String], candidate: [String]) -> [String] {
        var output = censored

        for (index, line) in censored.enumerated() {
            guard containsFullCensor(line) else { continue }

            let censoredWords = line.split(separator: " ")
            guard let match = candidate.first(where: { candidateLine in
                let candidateWords = candidateLine.split(separator: " ")
                return candidateWords.count == censoredWords.count
                    && wordsMatchExceptCensored(censoredWords, candidateWords)
            }) else { continue }

            let candidateWords = match.split(separator: " ")
            var rebuilt = [String]()
            for (i, word) in censoredWords.enumerated() {
                if containsFullCensor(String(word)), i < candidateWords.count {
                    rebuilt.append(String(candidateWords[i]))
                } else {
                    rebuilt.append(String(word))
                }
            }
            output[index] = rebuilt.joined(separator: " ")
        }

        return output
    }

    /// True if every non-censored word matches exactly (case-insensitive) between the censored line and a
    /// candidate line.
    private static func wordsMatchExceptCensored(
        _ censoredWords: [Substring],
        _ candidateWords: [Substring]
    ) -> Bool {
        guard censoredWords.count == candidateWords.count else { return false }
        for (a, b) in zip(censoredWords, candidateWords) {
            if containsFullCensor(String(a)) { continue }
            if a.lowercased() != b.lowercased() { return false }
        }
        return true
    }

    /// Same idea as `fill(lines:...)` but operating on the karaoke per-syllable model.
    static func fillKaraoke(
        lines: [KaraokeLineDto],
        query: LyricsSearchQuery,
        options: LyricsOptions,
        cache: CandidateCache? = nil
    ) -> [KaraokeLineDto] {
        let plainLines = lines.map(\.plainText)
        guard plainLines.contains(where: { containsFullCensor($0) }) else {
            return lines
        }

        var resolvedPlainLines = plainLines
        if let cache {
            for fallbackLines in cache.candidates(query: query, options: options) {
                resolvedPlainLines = attemptFill(censored: resolvedPlainLines, candidate: fallbackLines)
                if !resolvedPlainLines.contains(where: { containsFullCensor($0) }) { break }
            }
        } else {
            let fallbackSources: [LyricsRepository] = [
                LrclibLyricsRepository.shared,
                GeniusLyricsRepository.shared,
                LrcRedLyricsRepository.shared,
            ]
            for source in fallbackSources {
                guard let fallbackLines = try? source.getLyrics(query, options: options).lines.map(\.content),
                      !fallbackLines.isEmpty else { continue }

                resolvedPlainLines = attemptFill(censored: resolvedPlainLines, candidate: fallbackLines)

                if !resolvedPlainLines.contains(where: { containsFullCensor($0) }) {
                    break
                }
            }
        }

        guard resolvedPlainLines != plainLines else { return lines } // nothing resolved, no rebuild needed

        var output = lines
        for (index, line) in lines.enumerated() {
            guard plainLines[index] != resolvedPlainLines[index] else { continue }
            output[index] = rebuildLineWithResolvedWords(
                original: line,
                originalPlainWords: plainLines[index].split(separator: " "),
                resolvedPlainWords: resolvedPlainLines[index].split(separator: " ")
            )
        }
        return output
    }

    /// Walks the line's syllables, grouping them into words the same way the rendering layer does
    /// (KaraokeLineView's `words` grouping.
    private static func rebuildLineWithResolvedWords(
        original: KaraokeLineDto,
        originalPlainWords: [Substring],
        resolvedPlainWords: [Substring]
    ) -> KaraokeLineDto {
        var wordGroups: [[KaraokeSyllableDto]] = []
        var current: [KaraokeSyllableDto] = []
        for syllable in original.syllables {
            let previousContinues = current.last?.isPartOfWord ?? false
            if current.isEmpty || previousContinues {
                current.append(syllable)
            } else {
                wordGroups.append(current)
                current = [syllable]
            }
        }
        if !current.isEmpty { wordGroups.append(current) }

        guard wordGroups.count == originalPlainWords.count,
              wordGroups.count == resolvedPlainWords.count else {
            return original // word-count mismatch — bail out, leave line untouched
        }

        var newSyllables: [KaraokeSyllableDto] = []
        for (groupIndex, group) in wordGroups.enumerated() {
            if containsFullCensor(String(originalPlainWords[groupIndex])) {
                newSyllables.append(KaraokeSyllableDto(
                    text: String(resolvedPlainWords[groupIndex]),
                    startMs: group.first?.startMs ?? 0,
                    endMs: group.last?.endMs ?? group.first?.startMs ?? 0,
                    // The merged syllable stands in for the whole word, so its forward-attachment behavior
                    // (does the *next* word glue onto it) should come from the *last* original syllable.
                    isPartOfWord: group.last?.isPartOfWord ?? false
                ))
            } else {
                newSyllables.append(contentsOf: group)
            }
        }

        var updated = original
        updated.syllables = newSyllables
        return updated
    }
}
