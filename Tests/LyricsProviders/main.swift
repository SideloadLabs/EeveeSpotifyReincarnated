import Foundation

// Host substitutes for the app's localized UI and protobuf payload.
enum EeveeSpotify { static let version = "test" }
enum URLSessionHelper { static let CFNetworkVersion = "test", DarwinVersion = "test" }
func writeDebugLog(_ value: String) {}
func eeveeLog(_ format: String, _ args: CVarArg...) {}
func learnCapturedTrackIsrc(trackId: String, isrc: String) {}
extension String {
    var localized: String { self }
    var strippedTrackTitle: String { components(separatedBy: " (").first ?? self }
    var lyricsNoteIfEmpty: String { isEmpty ? "♪" : self }
    var range: NSRange { NSRange(startIndex..., in: self) }
    func removeMatches(_ pattern: String) -> String {
        try! NSRegularExpression(pattern: pattern)
            .stringByReplacingMatches(in: self, range: range, withTemplate: "")
    }
    var isCanBeRomanizedLanguage: Bool { false }
    func firstMatch(_ pattern: String) -> NSTextCheckingResult? {
        try! NSRegularExpression(pattern: pattern).firstMatch(in: self, range: NSRange(startIndex..., in: self))
    }
    static func ~= (lhs: String, rhs: String) -> Bool { lhs.firstMatch(rhs) != nil }
    func containsInsensitive(_ other: String) -> Bool { localizedCaseInsensitiveContains(other) }
}
extension Array where Element == String { var canBeRomanized: Bool { false } }
extension UserDefaults {
    static let lyricsOptions = LyricsOptions(romanization: false, lrclibUrl: "https://127.0.0.1/api",
        geniusFallback: false, showFallbackReasons: false, hideOnError: false)
    static let effectiveSpicyLyricsApiKey = "test"
}
struct LyricsTranslationDto {
    var languageCode: String
    var lines: [String]
}

struct LyricsDto {
    var lines: [LyricsLineDto]
    var timeSynced: Bool
    var romanization: LyricsRomanizationStatus
    var providerCredit: String?
    var translation: LyricsTranslationDto? = nil
}

final class KaraokeLyricsStore {
    static let shared = KaraokeLyricsStore()
    private(set) var publications = 0
    func set(trackId: String, lyrics: KaraokeLyricsDto) { publications += 1 }
    // Parse-time handoffs are records now, not display publications
    // (audit2 A-1); the stub counts both as handoffs to the store.
    func recordParsed(trackId: String, lyrics: KaraokeLyricsDto) { publications += 1; last = lyrics }
    private(set) var last: KaraokeLyricsDto?
}

final class ProviderFixture: URLProtocol {
    enum Reply { case http(Int, String), offline }
    static var replies: [Reply] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(!Self.replies.isEmpty, "unexpected extra request to \(String(describing: request.url))")
        switch Self.replies.removeFirst() {
        case .offline: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .http(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}
// Upstream providers create their own sessions; route them to the fixture.
extension URLSessionConfiguration {
    @objc class func fixtureDefault() -> URLSessionConfiguration {
        let configuration = fixtureDefault()
        configuration.protocolClasses = [ProviderFixture.self]
        return configuration
    }
    @objc class func fixtureEphemeral() -> URLSessionConfiguration {
        let configuration = fixtureEphemeral()
        configuration.protocolClasses = [ProviderFixture.self]
        return configuration
    }
}
for (original, fixture) in [("defaultSessionConfiguration", #selector(URLSessionConfiguration.fixtureDefault)),
                            ("ephemeralSessionConfiguration", #selector(URLSessionConfiguration.fixtureEphemeral))] {
    method_exchangeImplementations(class_getClassMethod(URLSessionConfiguration.self, NSSelectorFromString(original))!,
                                   class_getClassMethod(URLSessionConfiguration.self, fixture)!)
}
let options = UserDefaults.lyricsOptions
let query = LyricsSearchQuery(title: "Song", primaryArtist: "Artist", spotifyTrackId: "0000000000000000000001")
let lrc = LrclibLyricsRepository.shared
let petit = PetitLyricsRepository()
let genius = GeniusLyricsRepository()
let spicy = SpicyLyricsRepository.shared

func fetch(_ repo: LyricsRepository, _ replies: [ProviderFixture.Reply]) throws -> LyricsDto {
    ProviderFixture.replies = replies
    defer { precondition(ProviderFixture.replies.isEmpty, "a reply was not requested") }
    return try repo.getLyrics(query, options: options)
}
func download(_ repo: LyricsRepository, _ replies: [ProviderFixture.Reply]) throws -> LyricsDto {
    try LyricsDownloadHTTP.perform(isCancelled: { false }) { try fetch(repo, replies) }
}

// Playback and downloads read the same provider answer the same way without dropping the final non-empty line.
let lrcBody = #"{"name":"Song","artistName":"Artist","instrumental":false,"plainLyrics":"first\nlast"}"#
let result1 = try fetch(lrc, [.http(200, lrcBody)])
precondition(result1.lines.map(\.content) == ["first", "last"])
let result2 = try download(lrc, [.http(200, lrcBody)])
precondition(result2.lines.map(\.content) == ["first", "last"])
let lrcTrailingNewlineBody = #"{"name":"Song","artistName":"Artist","instrumental":false,"plainLyrics":"first\nlast\n"}"#
let resultTrailing = try fetch(lrc, [.http(200, lrcTrailingNewlineBody)])
precondition(resultTrailing.lines.map(\.content) == ["first", "last"])
let result3 = try fetch(lrc, [.http(200, #"{"name":"Song","artistName":"Artist","instrumental":true}"#)])
precondition(result3.lines.isEmpty)

// Lrclib: a failed request stays "no such song" in playback, as upstream. A
// download sees the failure, and only LRCLIB's own 404 is a missing song.
do { _ = try fetch(lrc, [.http(500, "{}"), .http(500, "{}")]); fatalError("playback failure changed") } catch LyricsError.noSuchSong {}
do { _ = try download(lrc, [.http(404, "{}"), .http(404, "{}")]); fatalError("missing accepted") } catch LyricsError.noSuchSong {}
do { _ = try download(lrc, [.http(500, "{}")]); fatalError("server error accepted") }
catch let error as LyricsProviderHTTPError { precondition(error.status == 500) }

// Offline is a transport error for every provider, not a missing song.
for (repository, replies) in [(lrc, 1), (petit, 1), (genius, 1), (spicy, 1)] as [(LyricsRepository, Int)] {
    do { _ = try download(repository, Array(repeating: .offline, count: replies)); fatalError("offline accepted") }
    catch let error as URLError { precondition(error.code == .notConnectedToInternet) }
}

let search = #"{"response":{"sections":[{"hits":[{"result":{"id":12,"title":"Song","artist_names":"Artist"}}]}]}}"#
// A word Genius could not make out ("[?]") does not take its line away; the section headers still go.
let unclear = #"{"response":{"song":{"title":"Song","artist_names":"Artist","language":"en","lyrics":{"plain":"[Verse 1: Artist] [x2]\nEating on [?], every day\n[?] at the start\n[Outro]\nlast"}}}}"#
let unclearResult = try fetch(genius, [.http(200, search), .http(200, unclear)])
precondition(unclearResult.lines.map(\.content) == ["Eating on [?], every day", "[?] at the start", "last"], "a line with [?] was lost")

let song = #"{"response":{"song":{"title":"Song","artist_names":"Artist","language":"en","lyrics":{"plain":"[Verse]\nkeep this line"}}}}"#
let result4 = try download(genius, [.http(200, search), .http(200, song)])
precondition(result4.lines.map(\.content) == ["keep this line"])

func petitXML(_ text: String, type: Int = 1, available: Int = 1) -> String {
    let data = Data(text.utf8).base64EncodedString()
    return "<response><songs><song><lyricsId>1</lyricsId><title>Song</title><artist>Artist</artist><availableLyricsType>\(available)</availableLyricsType><lyricsType>\(type)</lyricsType><lyricsData>\(data)</lyricsData></song></songs></response>"
}
let xml = petitXML("first\nlast")
let result5 = try download(petit, [.http(200, xml), .http(200, xml)])
precondition(result5.lines.map(\.content) == ["first", "last"])

// Petit answers a word-synced request with its line-synced binary: the plain text is asked for instead.
let result5b = try fetch(petit, [.http(200, petitXML("", type: 0, available: 3)),
    .http(200, petitXML("MHDROBJT", type: 2, available: 3)), .http(200, petitXML("first\r\nlast", available: 3))])
precondition(result5b.lines.map(\.content) == ["first", "last"], "Petit's plain text was not served")

// Spicy publishes karaoke for the playing song only; a download leaves the
// small karaoke store to playback. A queued (503) download is retried later.
let spicyLine = #"{"Type":"Line","Content":[{"Type":"Vocal","Text":"words","StartTime":2.5,"EndTime":3}]}"#
let result6 = try fetch(spicy, [.http(200, spicyLine)])
precondition(result6.lines.first?.offsetMs == 2500 && KaraokeLyricsStore.shared.publications == 1)
let result7 = try download(spicy, [.http(200, spicyLine)])
precondition(result7.lines.first?.content == "words" && KaraokeLyricsStore.shared.publications == 1)
do { _ = try download(spicy, [.http(503, "")]); fatalError("queued accepted") }
catch let error as LyricsProviderHTTPError { precondition(error.status == 503) }
do { _ = try download(spicy, [.http(404, "")]); fatalError("missing accepted") } catch LyricsError.noSuchSong {}
do { _ = try fetch(spicy, [.http(500, "{}")]); fatalError("playback failure changed") } catch LyricsError.noSuchSong {}

// lrc.red closes every line with its end time: the last word stops there, so the pause after it is kept.
let timedHits = #"{"hits":[{"isrc":"XX0000000002","title":"Song","artist":"Artist"}],"next":null}"#
let timedTrack = #"{"isrc":"XX0000000002","title":"Song","artist":"Artist","sync":"word"}"#
let timedLrc = "[00:10.00]<00:10.00>one <00:11.00>two <00:12.00>\n[00:30.00]<00:30.00>three <00:31.50>\n[00:31.00]<00:31.00>four <00:36.00>five <00:37.00>"
_ = try fetch(LrcRedLyricsRepository.shared, [.http(200, timedHits), .http(200, timedTrack), .http(200, timedLrc), .http(404, "")])
let timed = KaraokeLyricsStore.shared.last?.lines ?? []
precondition(timed.map(\.endMs) == [12000, 31000, 37000], "line ends: \(timed.map(\.endMs))")
precondition(timed.map { $0.syllables.last!.endMs } == [12000, 31000, 37000], "a last word was stretched")

// Audit D1: a 429 surfaces as the typed rate-limit error in the
// playback path too — never as a missing song or a decode failure —
// so the cascade's cooldowns engage outside downloads. (LRCLIB and
// LiriQo convert at the same layer — LrclibLyricsRepository.perform
// plus its getRecord rethrow, and the shared
// LyricsProviderSupport.perform — but LRCLIB's request count per
// lookup varies with its IPv4-direct fallback, so it is not
// fixture-asserted here.)
do { _ = try fetch(petit, [.http(429, "")]); fatalError("petit 429 accepted") } catch is LyricsRequestLimitError {}
do { _ = try fetch(genius, [.http(429, "")]); fatalError("genius 429 accepted") } catch is LyricsRequestLimitError {}
do { _ = try fetch(spicy, [.http(429, "")]); fatalError("spicy 429 accepted") } catch is LyricsRequestLimitError {}
// lrc.red: a record without "sync" is served as plain lyrics, with the translation its TTML carries.
let redHits = #"{"hits":[{"isrc":"XX0000000001","title":"Song","artist":"Artist"}],"next":null}"#
let redTrack = #"{"isrc":"XX0000000001","title":"Song","artist":"Artist"}"#
let redTTML = #"<tt xmlns:itunes="i"><head><metadata><translations><translation type="subtitle" xml:lang="es"><text for="L1">la primera frase de la canción</text><text for="L2">la última frase de la canción</text></translation></translations></metadata></head><body><div><p itunes:key="L1">the first line of this song</p><p itunes:key="L2">the last line of this song</p></div></body></tt>"#
let red = try fetch(LrcRedLyricsRepository.shared, [.http(200, redHits), .http(200, redTrack), .http(200, redTTML)])
precondition(red.lines.map(\.content) == ["the first line of this song", "the last line of this song"])
precondition(red.translation?.languageCode == "es" && red.translation?.lines.last == "la última frase de la canción", "lrc.red translation lost")

print("Providers: playback unchanged; downloads read the same text and keep failures apart from missing songs")
