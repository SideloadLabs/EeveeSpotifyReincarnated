import Foundation

var logged: [String] = []
func writeDebugLog(_ message: String) { logged.append(message) }

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

let englishBody = [
    "We were sitting down under the moonlight",
    "It was kind of cold at twelve o'clock midnight",
    "I remember when you held me from behind",
    "You were so warm that I forgot I was outside",
    "Forever and ever, I'll never forget",
    "Everything we've done will always stay in my mind"
]

let japaneseTranslation = [
    "月明かりの下に座っていた",
    "真夜中の12時は少し寒かった",
    "後ろから抱きしめてくれたのを覚えている",
    "君がとても暖かくて、外にいることを忘れた",
    "いつまでも、決して忘れない",
    "私たちがしてきたすべてが心に残り続ける"
]

let japaneseBody = [
    "誰もいない駅のホームで君を待っていた",
    "降り始めた雨が傘を叩く音が聞こえる",
    "遠くで電車の灯りがゆっくり近づいてくる",
    "あの日の約束をまだ覚えているだろうか",
    "季節は巡って同じ空を見上げている",
    "声に出さなくても気持ちは届くはずだから"
]

let englishTranslation = [
    "I was waiting for you on the empty station platform",
    "I can hear the rain starting to tap against my umbrella",
    "The lights of a train are slowly drawing closer in the distance",
    "Do you still remember the promise we made that day",
    "The seasons turn and we look up at the same sky",
    "Even without words, these feelings should reach you"
]

// No translation supplied: nothing to adopt.
check(LyricsTranslationVerification.verified(nil, originalLines: englishBody) == nil,
      "a nil translation produced a value")

// A genuine translation into another language is kept as-is.
let kept = LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "ja", lines: japaneseTranslation),
    originalLines: englishBody
)
check(kept?.languageCode == "ja" && kept?.lines == japaneseTranslation,
      "a genuine Japanese translation of English lyrics was dropped or altered")

// The reported bug: a "translation" that is the original lyrics again,
// whatever language it claims to be, is dropped.
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "ja", lines: englishBody),
    originalLines: englishBody
) == nil, "a translation identical to the original lyrics was adopted")

// Identity is judged on trimmed text: padding must not smuggle the
// original lines past the check.
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "ja", lines: englishBody.map { "  \($0) \n" }),
    originalLines: englishBody
) == nil, "a whitespace-padded copy of the original lyrics was adopted")

// A translation tagged with the lyrics' own language is dropped even
// when its lines differ (a reworded same-language sheet is not a
// translation into another language).
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "en", lines: englishTranslation),
    originalLines: englishBody
) == nil, "an English-tagged translation of English lyrics was adopted")

// Region suffixes do not disguise the lyrics' own language either.
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "en-US", lines: englishTranslation),
    originalLines: englishBody
) == nil, "an en-US-tagged translation of English lyrics was adopted")

// Same-language in the other direction: a Japanese-tagged sheet over
// Japanese lyrics (the romanization/kana shape providers ship in the
// translation field) is dropped.
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "ja", lines: japaneseTranslation),
    originalLines: japaneseBody
) == nil, "a Japanese-tagged translation of Japanese lyrics was adopted")

// A genuine translation of Japanese lyrics into English is kept.
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "en", lines: englishTranslation),
    originalLines: japaneseBody
) != nil, "a genuine English translation of Japanese lyrics was dropped")

// A genuine translation whose line count differs from the body is the
// alignment layer's concern, not this gate's: it is kept.
check(LyricsTranslationVerification.verified(
    LyricsTranslationDto(languageCode: "ja", lines: Array(japaneseTranslation.prefix(4))),
    originalLines: englishBody
) != nil, "a genuine shorter translation was dropped")

print("LyricsTranslationVerification: all checks passed")
