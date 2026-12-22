import Foundation

// Seed the production Eevee header cache with a request object only. No request is sent.
@_cdecl("SAPSeedEeveeTestHeaders")
public func seedEeveeTestHeaders() {
    var request = URLRequest(url: URL(string: "https://spclient.wg.spotify.com/test-only")!)
    request.setValue("Bearer TEST_ONLY_NOT_REAL", forHTTPHeaderField: "Authorization")
    request.setValue("58bd3c95768941ea9eb4350aaa033eb3", forHTTPHeaderField: "X-Client-Id")
    request.setValue("en-UA;q=1.00, ru-UA;q=0.67, uk-UA;q=0.33", forHTTPHeaderField: "Accept-Language")
    request.setValue("Europe/Kyiv", forHTTPHeaderField: "Time-Zone")
    request.setValue("do not forward", forHTTPHeaderField: "X-Private-Noise")
    PixieAuthentication.capture(request, session: nil)
}
