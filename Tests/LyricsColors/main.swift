import Foundation

// LyricsColorResolver: the single color decision for every lyrics
// delivery path. The defect this pins down is the one from the
// 2026-12-08 device screenshots: Eevee paired dark backgrounds with
// a fixed black line color, leaving the NPV lyrics card dark-on-dark
// and unreadable.
//
// The background model (2026-12-09): two-way. Spotify's original
// colors when they are on and present; otherwise the user's static
// color; with no static color stored, a fixed neutral gray. The
// player background (normalized by a user factor) used to be the
// middle option and was removed — what these checks pin is that
// every background the two-way model can produce still gets text
// colors that meet the contrast floor.

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        print("FAIL: \(message)")
    }
}

typealias Palette = LyricsColorResolver.Palette

func autoSettings() -> LyricsColorOptions {
    LyricsColorOptions(displayOriginalColors: false, useStaticColor: false,
                       staticColor: "", normalizationFactor: 0.5)
}

func readable(_ palette: Palette, _ context: String) {
    let lineContrast = LyricsColorResolver.contrastRatio(palette.line, palette.background)
    let activeContrast = LyricsColorResolver.contrastRatio(palette.activeLine, palette.background)
    check(lineContrast >= LyricsColorResolver.minimumTextContrast,
          "\(context): line contrast \(lineContrast) < floor on bg \(String(palette.background, radix: 16))")
    check(activeContrast >= LyricsColorResolver.minimumTextContrast,
          "\(context): active contrast \(activeContrast) < floor on bg \(String(palette.background, radix: 16))")
    check(palette.activeLine != palette.line, "\(context): active line indistinguishable from line")
}

// 1. No original, no static color: the fixed neutral fallback, with
//    readable derived text (not the old fixed black/white pair).
let fallbackPalette = LyricsColorResolver.resolve(settings: autoSettings(), original: nil)
check(fallbackPalette.background == LyricsColorResolver.fallbackBackground,
      "no static color should fall back to the neutral gray")
readable(fallbackPalette, "fallback background")

// 2. Sweep: whatever static background goes in, the resolved text
//    colors meet the contrast floor against it.
for r in stride(from: 0, through: 255, by: 51) {
    for g in stride(from: 0, through: 255, by: 51) {
        for b in stride(from: 0, through: 255, by: 51) {
            var settings = autoSettings()
            settings.staticColor = String(format: "%02X%02X%02X", r, g, b)
            let palette = LyricsColorResolver.resolve(settings: settings, original: nil)
            check(palette.background == 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b),
                  "sweep: static background not used verbatim")
            readable(palette, "sweep \(settings.staticColor)")
        }
    }
}

// 3. Static backgrounds, both ends of the range.
var lightStatic = autoSettings()
lightStatic.staticColor = "F5F5F5"
let lightPalette = LyricsColorResolver.resolve(settings: lightStatic, original: nil)
check(lightPalette.background == 0xFFF5_F5F5, "static light background not used")
readable(lightPalette, "static light")
check(LyricsColorResolver.relativeLuminance(lightPalette.line) < 0.2,
      "static light: line color should be dark")

var darkStatic = autoSettings()
darkStatic.staticColor = "101018"
let darkPalette = LyricsColorResolver.resolve(settings: darkStatic, original: nil)
readable(darkPalette, "static dark")
check(LyricsColorResolver.relativeLuminance(darkPalette.line) > 0.25,
      "static dark: line color should be light")

// 4. Custom colors that are already readable are delivered exactly
//    as picked (background, line, active line — all three).
var custom = autoSettings()
custom.staticColor = "FFFFFF"
custom.useCustomLineColor = true
custom.customLineColor = "333333"
custom.useCustomActiveLineColor = true
custom.customActiveLineColor = "000000"
let customPalette = LyricsColorResolver.resolve(settings: custom, original: nil)
check(customPalette == Palette(background: 0xFFFF_FFFF, line: 0xFF33_3333, activeLine: 0xFF00_0000),
      "readable custom colors were not delivered as picked: \(customPalette)")

// 5. A custom pick that would be unreadable is corrected, not
//    shipped: black text on a black background cannot come out.
var badCustom = autoSettings()
badCustom.staticColor = "000000"
badCustom.useCustomLineColor = true
badCustom.customLineColor = "000000"
badCustom.useCustomActiveLineColor = true
badCustom.customActiveLineColor = "000000"
let corrected = LyricsColorResolver.resolve(settings: badCustom, original: nil)
check(corrected.line != LyricsColorResolver.black, "unreadable custom line color shipped as-is")
readable(corrected, "corrected custom")

// 6. displayOriginalColors keeps its long-standing behavior: with
//    an original present it is returned untouched (the pass-through
//    depends on this); without one the Eevee palette applies — the
//    static color when one is stored, the neutral fallback when not.
var originalSettings = autoSettings()
originalSettings.displayOriginalColors = true
let original = Palette(background: 0xFF40_4040, line: 0xFFB0_B0B0, activeLine: 0xFFFF_FFFF)
check(LyricsColorResolver.resolve(settings: originalSettings, original: original) == original,
      "displayOriginalColors no longer returns the original colors untouched")
check(LyricsColorResolver.resolve(settings: originalSettings, original: nil).background
        == LyricsColorResolver.fallbackBackground,
      "displayOriginalColors without original and without static should use the fallback")
originalSettings.staticColor = "203040"
check(LyricsColorResolver.resolve(settings: originalSettings, original: nil).background == 0xFF20_3040,
      "displayOriginalColors without original should use the static color")
readable(LyricsColorResolver.resolve(settings: originalSettings, original: nil),
         "displayOriginalColors without original")

// 7. Settings backward compatibility: JSON written by older builds
//    (four keys only) still decodes, with the text colors automatic;
//    the extended form round-trips.
let legacyJSON = Data(#"{"displayOriginalColors":true,"useStaticColor":true,"staticColor":"224466","normalizationFactor":0.5}"#.utf8)
let legacy = try JSONDecoder().decode(LyricsColorOptions.self, from: legacyJSON)
check(legacy.displayOriginalColors && legacy.useStaticColor && legacy.staticColor == "224466",
      "legacy settings JSON no longer decodes")
check(legacy.lineColorOverride == nil && legacy.activeLineColorOverride == nil,
      "legacy settings should leave the text colors automatic")
let roundTripped = try JSONDecoder().decode(
    LyricsColorOptions.self, from: JSONEncoder().encode(custom))
check(roundTripped == custom, "extended settings do not round-trip")
// Settings written while the accent-as-lyrics-color toggles existed
// still decode (the fields are retained, unused, after the removal).
let accentEraJSON = Data(#"{"displayOriginalColors":false,"useStaticColor":false,"staticColor":"","normalizationFactor":0.5,"useAccentAsBackground":true,"useAccentAsActiveLine":true}"#.utf8)
let accentEra = try JSONDecoder().decode(LyricsColorOptions.self, from: accentEraJSON)
check(accentEra.useAccentAsBackground == true && accentEra.useAccentAsActiveLine == true,
      "settings written by the accent-era builds no longer decode")

// 8. Hex parsing keeps the old shapes.
check(LyricsColorResolver.parseHex("FF0000") == 0xFFFF_0000, "parseHex RRGGBB")
check(LyricsColorResolver.parseHex("FFF") == 0xFFFF_FFFF, "parseHex RGB")
check(LyricsColorResolver.parseHex("") == nil, "parseHex empty must be nil (was a near-transparent black)")
check(LyricsColorResolver.parseHex("ZZZZZZ") == nil, "parseHex garbage must be nil")

// 9. Delivery-time resolution: the same payload inputs resolved
//     again after a settings change produce the new colors. This is
//     what the prefetch handoff and the saved-lyrics serve rely on —
//     colors are never a property of the stored/fetched payload.
var beforeChange = autoSettings()
beforeChange.staticColor = "203040"
let firstDelivery = LyricsColorResolver.resolve(settings: beforeChange, original: nil)
var afterChange = beforeChange
afterChange.staticColor = "E8E0D0"
afterChange.useCustomLineColor = true
afterChange.customLineColor = "202020"
let secondDelivery = LyricsColorResolver.resolve(settings: afterChange, original: nil)
check(secondDelivery.background == 0xFFE8_E0D0 && secondDelivery != firstDelivery,
      "re-resolving after a settings change did not produce the new colors")
check(secondDelivery.line == 0xFF20_2020,
      "re-resolving after a settings change did not pick up the new line color")

// 10. A picked text color applies over the original background
//     (2026-12-14): with Display Original Colors on, changing a
//     text color used to change nothing. The background and the
//     unpicked line stay Spotify's; the pick is contrast-checked.
var originalWithPick = originalSettings
originalWithPick.useCustomLineColor = true
originalWithPick.customLineColor = "FFE080"
let pickedOverOriginal = LyricsColorResolver.resolve(settings: originalWithPick, original: original)
check(pickedOverOriginal.background == original.background,
      "text pick over original changed the background")
check(pickedOverOriginal.line == 0xFFFF_E080,
      "text pick over original background was not applied")
check(pickedOverOriginal.activeLine == original.activeLine,
      "unpicked active line over original should stay Spotify's")
check(originalWithPick.hasTextColorOverrides,
      "hasTextColorOverrides missed a picked line color")

// 11. Per-surface background picks decode from legacy settings as
//     absent (follow the palette) and round-trip when set.
check(legacy.cardBackgroundOverride == nil && legacy.fullscreenBackgroundOverride == nil,
      "legacy settings should leave the surface backgrounds following the palette")
var surfaces = autoSettings()
surfaces.useCustomCardBackground = true
surfaces.customCardBackground = "112233"
surfaces.useCustomFullscreenBackground = true
surfaces.customFullscreenBackground = "445566"
let surfacesRoundTripped = try JSONDecoder().decode(
    LyricsColorOptions.self, from: JSONEncoder().encode(surfaces))
check(surfacesRoundTripped == surfaces
        && surfacesRoundTripped.cardBackgroundOverride == "112233"
        && surfacesRoundTripped.fullscreenBackgroundOverride == "445566",
      "per-surface background picks do not round-trip")

if failures > 0 {
    print("LyricsColors: \(failures) check(s) failed")
    exit(1)
}
print("LyricsColors: two-way background model, contrast guarantee, custom colors and settings compatibility passed")
