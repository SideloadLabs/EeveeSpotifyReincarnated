import Foundation
import Orion

// Sibling delegate to SPTDataLoaderService. Some regions (e.g. gae2) ship
// bootstrap / customize / PAM responses through this delegate instead — without
// hooking both, server-rendered free-tier strings slip through.
class HttpClientURLSessionHook: ClassHook<NSObject>, SpotifySessionDelegate {
    typealias Group = SpotifySessionResponsesGroup
    static let targetName = "Connectivity_HttpClientKit.HttpClientURLSession"

    func URLSession(
        _ session: URLSession,
        task: URLSessionDataTask,
        didCompleteWithError error: Error?
    ) {
        if let completion = HomeFeedResponses.finish(task, error: error) {
            if let body = completion.body { orig.URLSession(session, dataTask: task, didReceiveData: body) }
            orig.URLSession(session, task: task, didCompleteWithError: error)
            return
        }
        guard HomeFeedResponses.route(task.currentRequest?.url) == .originalHooks else {
            orig.URLSession(session, task: task, didCompleteWithError: error)
            return
        }
        captureAccessToken(from: task.currentRequest, session: session)

        guard let url = task.currentRequest?.url else {
            orig.URLSession(session, task: task, didCompleteWithError: error)
            return
        }

        if CasitaResponseProbe.shouldProbe(url) {
            CasitaResponseProbe.flush(task, url: url)
        }

        if SpotifyResponsePatcher.consumeSynthesizedLyricsTask(task) {
            URLSessionHelper.shared.discardData(for: task)
            return
        }

        if SpotifyResponsePatcher.shouldBlock(url) {
            URLSessionHelper.shared.discardData(for: task)
            orig.URLSession(session, dataTask: task, didReceiveData: SpotifyResponsePatcher.blockedResponseData(for: url))
            orig.URLSession(session, task: task, didCompleteWithError: nil)
            return
        }

        if SpotifyResponsePatcher.consumeCustomizeTask(task) {
            URLSessionHelper.shared.discardData(for: task)
            orig.URLSession(session, task: task, didCompleteWithError: nil)
            return
        }

        // Offline, a downloaded song's saved lyrics stand in for the failed request.
        if let saved = savedLyrics(forFailed: url, error: error) {
            URLSessionHelper.shared.discardData(for: task)
            DispatchQueue.main.async { [self] in
                if let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "2.0", headerFields: [:]) {
                    orig.URLSession(session, dataTask: task, didReceiveResponse: ok, completionHandler: { _ in })
                }
                orig.URLSession(session, dataTask: task, didReceiveData: saved)
                orig.URLSession(session, task: task, didCompleteWithError: nil)
            }
            return
        }

        guard error == nil, SpotifyResponsePatcher.shouldModify(url) else {
            URLSessionHelper.shared.discardData(for: task)
            orig.URLSession(session, task: task, didCompleteWithError: error)
            return
        }

        guard let buffer = URLSessionHelper.shared.obtainData(for: task) else {
            // marked for modify but no body bytes (0-byte/early-completion/redirect).
            // Always forward completion or Spotify hangs and gets watchdog-killed.
            // Customize: fall back to the persisted copy — the in-memory cache is
            // empty on the first completion of a fresh process (warm relaunch 304).
            if url.isCustomize, let cached = SpotifyResponsePatcher.cachedCustomizeData
                ?? UserDefaults.cachedCustomizeData {
                orig.URLSession(session, dataTask: task, didReceiveData: cached)
                orig.URLSession(session, task: task, didCompleteWithError: nil)
            } else {
                // Some Spotify builds complete "modified" tasks with 0 body bytes.
                // We previously forwarded completion only, which can crash callers that
                // assume at least one didReceiveData before completion.
                writeDebugLog("[HCUS] Missing buffered body for \(url.absoluteString) (taskId=\(task.taskIdentifier))")
                if url.isNebulaAttributes {
                    // A 304 slipped past the validator strip. Handing the core an
                    // empty attributes body would be worse than leaving it alone,
                    // so forward completion only and let it use its cache.
                    writeDebugLog("[HCUS] No attributes body to rewrite; left untouched")
                    orig.URLSession(session, task: task, didCompleteWithError: error)
                    return
                }
                orig.URLSession(session, dataTask: task, didReceiveData: Data())
                orig.URLSession(session, task: task, didCompleteWithError: error)
            }
            return
        }

        do {
            if url.isLyrics {
                if answerLyricsDownloadAsync(url, buffer: buffer, task: task, deliver: { [self] data in
                    DispatchQueue.main.async { [self] in
                        orig.URLSession(session, dataTask: task, didReceiveData: data)
                        orig.URLSession(session, task: task, didCompleteWithError: nil)
                    }
                }) { return }
                let originalLyrics = try? Lyrics(serializedBytes: buffer)

                // The download path's async shape, for the same reason: the
                // replacement fetch can take seconds, and semaphore-waiting
                // here would stall every other response on this session's
                // delegate queue behind it. Delivery happens when the routing
                // (official pass-through or replacement fetch, see
                // lyricsResponseData) finishes, on the main queue like every
                // other lyrics delivery: the consumer traps off it.
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    let lyricsPayload = lyricsResponseData(path: url.path, buffer: buffer, originalLyrics: originalLyrics, task: task)
                    DispatchQueue.main.async { [self] in
                        orig.URLSession(session, dataTask: task, didReceiveData: lyricsPayload)
                        orig.URLSession(session, task: task, didCompleteWithError: nil)
                    }
                }
                return
            }

            if let result = try SpotifyResponsePatcher.patch(url: url, buffer: buffer) {
                writeDebugLog("[HCUS] Patched \(result.tag.rawValue)")
                orig.URLSession(session, dataTask: task, didReceiveData: result.data)
                orig.URLSession(session, task: task, didCompleteWithError: nil)
                return
            }
            // patch() returned nil — no transform, but didReceiveData already
            // suppressed the original. Replay or consumer hangs.
            orig.URLSession(session, dataTask: task, didReceiveData: buffer)
            orig.URLSession(session, task: task, didCompleteWithError: nil)
        } catch {
            orig.URLSession(session, task: task, didCompleteWithError: error)
        }
    }

    func URLSession(
        _ session: URLSession,
        dataTask task: URLSessionDataTask,
        didReceiveResponse response: HTTPURLResponse,
        completionHandler handler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let route = HomeFeedResponses.route(task.currentRequest?.url)
        if route != .originalHooks {
            if route == .home { HomeFeedResponses.begin(task) }
            orig.URLSession(session, dataTask: task, didReceiveResponse: response, completionHandler: handler)
            return
        }
        if let url = task.currentRequest?.url, url.isCustomize, response.statusCode == 304 {
            // Warm relaunch: customize revalidates via ETag and returns 304 with no
            // body. The in-memory cache is empty in a fresh process, so fall back to
            // the persisted copy of the last patched response. Synthesizing a 200 and
            // replaying it keeps Spotify's disk-cached UNPATCHED config (ad flags) from
            // being consumed — the fingerprint behind relaunch crash/ads reports.
            // With no persisted copy yet (first-ever launch edge case) the 304 passes
            // through untouched; the next real 200 gets patched and persists.
            if let cached = SpotifyResponsePatcher.cachedCustomizeData
                ?? UserDefaults.cachedCustomizeData,
               let synthetic = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "2.0", headerFields: [:]) {
                orig.URLSession(session, dataTask: task, didReceiveResponse: synthetic, completionHandler: handler)
                orig.URLSession(session, dataTask: task, didReceiveData: cached)
                SpotifyResponsePatcher.markCustomizeTaskHandled(task)
                return
            }
            orig.URLSession(session, dataTask: task, didReceiveResponse: response, completionHandler: handler)
            return
        }

        guard let url = task.currentRequest?.url, url.isLyrics, response.statusCode != 200 else {
            orig.URLSession(session, dataTask: task, didReceiveResponse: response, completionHandler: handler)
            return
        }

        // Fetch on a background queue while holding the completion handler open.
        // Calling getLyricsDataForCurrentTrack synchronously here would block the
        // delegate queue and prevent subsequent delegate callbacks from firing.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            // With the cascade on this routes through the cascade
            // (lyricsErrorResponseData); off, it is the single-source
            // fetch it always was.
            let data = lyricsErrorResponseData(path: url.path, task: task)

            guard let lyricsData = data,
                  let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "2.0", headerFields: [:]) else {
                DispatchQueue.main.async { [self] in
                    orig.URLSession(session, dataTask: task, didReceiveResponse: response, completionHandler: handler)
                }
                return
            }

            DispatchQueue.main.async { [self] in
                SpotifyResponsePatcher.markSynthesizedLyricsTask(task)
                handler(.cancel)
                orig.URLSession(session, dataTask: task, didReceiveResponse: ok, completionHandler: { _ in })
                orig.URLSession(session, dataTask: task, didReceiveData: lyricsData)
                orig.URLSession(session, task: task, didCompleteWithError: nil)
            }
        }
    }

    func URLSession(
        _ session: URLSession,
        dataTask task: URLSessionDataTask,
        didReceiveData data: Data
    ) {
        switch HomeFeedResponses.route(task.currentRequest?.url) {
        case .home: HomeFeedResponses.append(data, for: task); return
        case .passthrough: orig.URLSession(session, dataTask: task, didReceiveData: data); return
        case .originalHooks: break
        }
        guard let url = task.currentRequest?.url else { return }
        if SpotifyResponsePatcher.shouldBlock(url) { return }
        if CasitaResponseProbe.shouldProbe(url) {
            CasitaResponseProbe.append(data, for: task)
        }
        if SpotifyResponsePatcher.shouldModify(url) {
            URLSessionHelper.shared.setOrAppend(data, for: task)
            return
        }
        orig.URLSession(session, dataTask: task, didReceiveData: data)
    }
}
