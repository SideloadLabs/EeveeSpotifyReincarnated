import Orion
import UIKit

class UIOpenURLContextHook: ClassHook<UIOpenURLContext> {
    func URL() -> URL {
        let url = orig.URL()

        if url.isOpenSpotifySafariExtension,
           let rewritten = Self.rewrittenSpotifyURL(from: url) {
            return rewritten
        }

        return url
    }

    private static func rewrittenSpotifyURL(from url: URL) -> URL? {
        guard let incoming = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let rawPath = incoming.percentEncodedPath
        let trimmed = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        guard !trimmed.isEmpty else { return nil }

        let slashIndex = trimmed.firstIndex(of: "/")
        let targetHost = (slashIndex.map { String(trimmed[..<$0]) } ?? trimmed).lowercased()
        guard targetHost == "open.spotify.com" else { return nil }

        var out = URLComponents()
        out.scheme = "https"
        out.host = targetHost
        if let slashIndex {
            out.percentEncodedPath = String(trimmed[slashIndex...])
        }
        out.percentEncodedQuery = incoming.percentEncodedQuery
        out.percentEncodedFragment = incoming.percentEncodedFragment
        return out.url
    }
}
