import Orion
import Intents

class INMediaItemHook: ClassHook<INMediaItem> {
    typealias Group = PremiumUIHooksGroup
    func identifier() -> String? {
        guard var identifier = orig.identifier() else {
            return nil
        }
        if identifier.contains("play-command") {
            let components = identifier.components(separatedBy: ":")
            // The payload segment is external data whose shape Spotify can
            // change at any time. If it no longer matches the expected form,
            // leave the identifier untouched instead of crashing.
            guard components.count > 2,
                  let jsonData = decodeSiriBase64(components[2]),
                  var json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
            else {
                return identifier
            }
            if let feedbackDetails = json["feedback_details"] as? [String: Any],
               feedbackDetails["restriction"] as? String == "play-as-radio" {
                guard var context = json["context"] as? [String: Any] else {
                    return identifier
                }

                var changed = false
                for key in ["url", "uri"] {
                    if let value = context[key] as? String, value.contains(":station") {
                        context[key] = value.removeMatches(":station")
                        changed = true
                    }
                }
                guard changed else { return identifier }
                json["context"] = context
                if let newData = try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes]) {
                    identifier = "spotify:play-command:\(newData.base64EncodedString())"
                }
            }
        }

        return identifier
    }
}

private func decodeSiriBase64(_ segment: String) -> Data? {
    var base64 = segment
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.count % 4
    if remainder != 0 { base64 += String(repeating: "=", count: 4 - remainder) }
    return Data(base64Encoded: base64)
}
