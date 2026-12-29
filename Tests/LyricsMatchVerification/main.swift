import Foundation

// Test doubles: LyricsIdentity.fingerprintComponent builds on
// String.strippedTrackTitle, whose real home (String+Extension.swift)
// imports UIKit and NaturalLanguage and cannot join a host suite.
// The two helpers below are that implementation verbatim — same
// regexes, same semantics — so the fingerprint under test is the
// production one.
extension String {
    var range: NSRange {
        NSRange(self.startIndex..., in: self)
    }

    func removeMatches(_ pattern: String) -> String {
        try! NSRegularExpression(pattern: pattern)
            .stringByReplacingMatches(
                in: self,
                range: self.range,
                withTemplate: ""
            )
    }

    var strippedTrackTitle: String {
        String(
            self
            .removeMatches("\\(.*\\)")
            .removeMatches("- .*")
            .trimmingCharacters(in: .whitespaces)
        )
    }
}

// LyricsMatchVerification: the acceptance checks every provider
// record must pass before its lyrics may be served for a query. The
// cases are the shapes the wrong-lyrics audit measured: a stripped-
// title retry adopting the vocal version for an instrumental query,
// a search pool degrading to an unverified first hit, records whose
// version descriptors (live, karaoke, sped up) change what the
// lyrics are.

var failures = 0

func check(_ condition: Bool, _ label: String) {
    if !condition {
        failures += 1
        print("FAIL: \(label)")
    }
}

// MARK: - Titles

check(LyricsMatchVerification.titlesMatch(queryTitle: "Our Memories", candidateTitle: "Our Memories"),
      "identical titles match")
check(LyricsMatchVerification.titlesMatch(queryTitle: "our memories", candidateTitle: "Our Memories"),
      "case differences match")
check(!LyricsMatchVerification.titlesMatch(queryTitle: "Our Memories", candidateTitle: "Other Song"),
      "a different song does not match")

// Version descriptors are part of the song's identity: the record
// for the vocal version must not answer an instrumental query, and
// vice versa — the stripped-title retry case from the audit.
check(!LyricsMatchVerification.titlesMatch(queryTitle: "Our Memories (Instrumental)", candidateTitle: "Our Memories"),
      "an instrumental query rejects the vocal record")
check(!LyricsMatchVerification.titlesMatch(queryTitle: "Our Memories", candidateTitle: "Our Memories (Instrumental)"),
      "a plain query rejects the instrumental record")
check(!LyricsMatchVerification.titlesMatch(queryTitle: "Song - Live", candidateTitle: "Song"),
      "a live tail is a different version")
check(!LyricsMatchVerification.titlesMatch(queryTitle: "Song", candidateTitle: "Song (Karaoke Version)"),
      "a karaoke record is a different version")

// Packaging-only descriptors describe the release, not the
// performance: the lyrics are the same with or without them.
check(LyricsMatchVerification.titlesMatch(queryTitle: "Song (Remastered)", candidateTitle: "Song"),
      "a remaster tag is packaging")
check(LyricsMatchVerification.titlesMatch(queryTitle: "Song", candidateTitle: "Song (2020 Remaster)"),
      "a dated remaster tag is packaging")
check(LyricsMatchVerification.titlesMatch(queryTitle: "Song (Explicit)", candidateTitle: "Song"),
      "an explicit tag is packaging")

// Featuring credits: one-sided is the norm in provider catalogues
// and still matches; two-sided credits must agree.
check(LyricsMatchVerification.titlesMatch(queryTitle: "Song (feat. Guest)", candidateTitle: "Song"),
      "a one-sided featuring credit matches")
check(LyricsMatchVerification.titlesMatch(queryTitle: "Song", candidateTitle: "Song (feat. Guest)"),
      "a one-sided featuring credit matches in the other direction")
check(LyricsMatchVerification.titlesMatch(queryTitle: "Song (feat. Guest)", candidateTitle: "Song (feat. Guest)"),
      "agreeing featuring credits match")
check(!LyricsMatchVerification.titlesMatch(queryTitle: "Song (feat. Guest)", candidateTitle: "Song (feat. Other)"),
      "disagreeing featuring credits do not match")

// MARK: - Artists

check(LyricsMatchVerification.artistsMatch(queryArtist: "ONE OK ROCK", candidateArtist: "ONE OK ROCK"),
      "identical artists match")
check(LyricsMatchVerification.artistsMatch(queryArtist: "one ok rock", candidateArtist: "ONE OK ROCK"),
      "artist case differences match")
check(LyricsMatchVerification.artistsMatch(queryArtist: "Artist A", candidateArtist: "Artist A & Artist B"),
      "a fuller credit containing the primary artist matches")
check(LyricsMatchVerification.artistsMatch(queryArtist: "Artist A & Artist B", candidateArtist: "Artist A"),
      "a primary-only credit matches a fuller one")
check(!LyricsMatchVerification.artistsMatch(queryArtist: "Artist A", candidateArtist: "Artist B"),
      "different artists do not match")
check(!LyricsMatchVerification.artistsMatch(queryArtist: "", candidateArtist: "Artist A"),
      "an empty query artist matches nothing")
check(!LyricsMatchVerification.artistsMatch(queryArtist: "Artist A", candidateArtist: ""),
      "an empty candidate artist matches nothing")

// MARK: - Durations

check(LyricsMatchVerification.durationsCompatible(querySeconds: nil, candidateSeconds: 200),
      "a missing query duration proves nothing and passes")
check(LyricsMatchVerification.durationsCompatible(querySeconds: 200, candidateSeconds: nil),
      "a missing candidate duration proves nothing and passes")
check(LyricsMatchVerification.durationsCompatible(querySeconds: 200, candidateSeconds: 200),
      "equal durations are compatible")
check(LyricsMatchVerification.durationsCompatible(querySeconds: 200, candidateSeconds: 210),
      "durations at the tolerance boundary are compatible")
check(!LyricsMatchVerification.durationsCompatible(querySeconds: 200, candidateSeconds: 211),
      "durations beyond the tolerance are a different version")
check(!LyricsMatchVerification.durationsCompatible(querySeconds: 200, candidateSeconds: 320),
      "an extended cut's duration is incompatible")

// MARK: - Placeholder lines

check(LyricsMatchVerification.isPlaceholderLyricLine("暂无歌词"),
      "the no-lyrics-yet placeholder is recognized")
check(LyricsMatchVerification.isPlaceholderLyricLine("暂无歌词，敬请期待"),
      "the no-lyrics-yet placeholder with its suffix is recognized")
check(LyricsMatchVerification.isPlaceholderLyricLine("纯音乐，请欣赏"),
      "the instrumental placeholder is recognized")
check(LyricsMatchVerification.isPlaceholderLyricLine("No lyrics available"),
      "the English placeholder is recognized")
check(!LyricsMatchVerification.isPlaceholderLyricLine("I know they don't like me that much"),
      "a real lyric line is not a placeholder")
check(!LyricsMatchVerification.isPlaceholderLyricLine(""),
      "an empty line is not a placeholder")

// MARK: - Genius translated titles

check(!LyricsMatchVerification.titlesMatch(queryTitle: "Краш", candidateTitle: "Краш (Crush)"),
      "the strict check still reads a translation in brackets as a descriptor")
check(LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Краш", candidateTitle: "Краш (Crush)"),
      "Genius's translation in brackets matches the plain Spotify title")
check(LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "ぽっかんカラー", candidateTitle: "ぽっかんカラー (Pokkan Color)"),
      "Genius's romanization in brackets matches the plain Spotify title")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Song", candidateTitle: "Song (Live)"),
      "a version word in brackets is not a translation")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Spring", candidateTitle: "Spring (Instrumental)"),
      "an instrumental is not a translation")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Song", candidateTitle: "Song (English Version)"),
      "another language's version is not a translation of the title")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Song", candidateTitle: "Song - Sped Up"),
      "a dash tail with a version word is not a translation")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Song - Slowed", candidateTitle: "Song (Canción)"),
      "a query with its own descriptor stays strict")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Song", candidateTitle: "Song"),
      "without a bracket segment only the strict check applies")
check(!LyricsMatchVerification.geniusTranslatedTitleMatches(queryTitle: "Краш", candidateTitle: "Другая (Crush)"),
      "the base titles must still agree")

// MARK: - Versions

check(!LyricsMatchVerification.versionsAgree("Blinding Lights", "Blinding Lights (Instrumental)"),
      "the sung song is not its instrumental")
check(!LyricsMatchVerification.versionsAgree("Song", "Song - Live at Wembley"), "the studio song is not a live take")
check(!LyricsMatchVerification.versionsAgree("Song (Live)", "Song"), "a live take is not the studio song")
check(LyricsMatchVerification.versionsAgree("Song (Inst.)", "Song - Instrumental"), "two ways to write an instrumental agree")
check(LyricsMatchVerification.versionsAgree("Краш (Crush)", "Краш"), "a translated title is not a version")
check(LyricsMatchVerification.versionsAgree("Song", "Song (feat. Guest) - 2011 Remaster"), "credits and remasters are not versions")
check(LyricsMatchVerification.versionsAgree("Song", "Song - Single Version"), "a single version is the same recording")
check(LyricsMatchVerification.versionsAgree("Levels", "Levels - Radio Edit"), "a radio edit is the song")
check(LyricsMatchVerification.versionsAgree("Losing It", "Losing It - Original Mix"), "the original mix is the song")
check(!LyricsMatchVerification.versionsAgree("Song", "Song - Guest Remix Radio Edit"), "the radio edit of a remix is a remix")
check(!LyricsMatchVerification.versionsAgree("Song", "Song - Club Mix"), "a club mix is not the song")

if failures > 0 {
    print("\(failures) check(s) failed")
    exit(1)
}

print("LyricsMatchVerification: all checks passed")
