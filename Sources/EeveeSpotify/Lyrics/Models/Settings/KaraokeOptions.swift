import Foundation

enum KaraokeTextAlignment: String, Codable, CaseIterable {
    case duet
    case leading
    case center
    case trailing

    var displayName: String {
        "karaoke_alignment_\(rawValue)".localized
    }
}

struct KaraokeOptions: Codable, Hashable {
    var textAlignment: KaraokeTextAlignment = .duet
    var reversedDirection = false
    var enabled = true
    var blurIntensity: Double = 1.5
    /// Word-synced highlighting inside the line-based view
    var wordSyncHighlight = true
    var inlineMiniView = true

    init(textAlignment: KaraokeTextAlignment = .duet, reversedDirection: Bool = false, enabled: Bool = true, blurIntensity: Double = 1.5, wordSyncHighlight: Bool = true, inlineMiniView: Bool = true) {
        self.textAlignment = textAlignment
        self.reversedDirection = reversedDirection
        self.enabled = enabled
        self.blurIntensity = blurIntensity
        self.wordSyncHighlight = wordSyncHighlight
        self.inlineMiniView = inlineMiniView
    }

    private enum CodingKeys: String, CodingKey {
        case textAlignment, reversedDirection, enabled, blurIntensity, wordSyncHighlight, inlineMiniView
    }

    // Settings saved before these fields existed must keep decoding.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        textAlignment = try container.decodeIfPresent(KaraokeTextAlignment.self, forKey: .textAlignment) ?? .duet
        reversedDirection = try container.decodeIfPresent(Bool.self, forKey: .reversedDirection) ?? false
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        blurIntensity = try container.decodeIfPresent(Double.self, forKey: .blurIntensity) ?? 1.5
        wordSyncHighlight = try container.decodeIfPresent(Bool.self, forKey: .wordSyncHighlight) ?? true
        inlineMiniView = try container.decodeIfPresent(Bool.self, forKey: .inlineMiniView) ?? true
    }
}
