import Foundation

// LyricsColorResolver: the single color decision for every lyrics
// delivery path. The defect this pins down is the one from the
// 2026-12-08 device screenshots: Eevee paired dark backgrounds
// (from the player background color of dark album art) with a fixed
// black line color, leaving the NPV lyrics card dark-on-dark and
// unreadable.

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

// 1. The screenshot cases: dark player backgrounds must not get
//    black text any more.
for raw in [UInt32(0xFF3A_2A20), 0xFF14_2027, 0xFF1A_1A2E, 0xFF00_0000] {
    let palette = LyricsColorResolver.resolve(
        settings: autoSettings(), original: nil, playerBackground: raw)
    readable(palette, "dark player background \(String(raw, radix: 16))")
    check(palette.line != LyricsColorResolver.black,
          "dark player background: line color is the old fixed black")
}

// 2. Sweep: whatever background goes in, the resolved text colors
//    meet the contrast floor against the resolved background.
for r in stride(from: 0, through: 255, by: 51) {
    for g in stride(from: 0, through: 255, by: 51) {
        for b in stride(from: 0, through: 255, by: 51) {
            let raw = UInt32(0xFF00_0000) | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
            let palette = LyricsColorResolver.resolve(
                settings: autoSettings(), original: nil, playerBackground: raw)
            readable(palette, "sweep \(String(raw, radix: 16))")
        }
    }
}

// 3. Static backgrounds, both ends of the range.
var lightStatic = autoSettings()
lightStatic.useStaticColor = true
lightStatic.staticColor = "F5F5F5"
let lightPalette = LyricsColorResolver.resolve(settings: lightStatic, original: nil, playerBackground: nil)
check(lightPalette.background == 0xFFF5_F5F5, "static light background not used")
readable(lightPalette, "static light")
check(LyricsColorResolver.relativeLuminance(lightPalette.line) < 0.2,
      "static light: line color should be dark")

var darkStatic = autoSettings()
darkStatic.useStaticColor = true
darkStatic.staticColor = "101018"
let darkPalette = LyricsColorResolver.resolve(settings: darkStatic, original: nil, playerBackground: nil)
readable(darkPalette, "static dark")
check(LyricsColorResolver.relativeLuminance(darkPalette.line) > 0.25,
      "static dark: line color should be light")

// 4. Custom colors that are already readable are delivered exactly
//    as picked (background, line, active line — all three).
var custom = autoSettings()
custom.useStaticColor = true
custom.staticColor = "FFFFFF"
custom.useCustomLineColor = true
custom.customLineColor = "333333"
custom.useCustomActiveLineColor = true
custom.customActiveLineColor = "000000"
let customPalette = LyricsColorResolver.resolve(settings: custom, original: nil, playerBackground: nil)
check(customPalette == Palette(background: 0xFFFF_FFFF, line: 0xFF33_3333, activeLine: 0xFF00_0000),
      "readable custom colors were not delivered as picked: \(customPalette)")

// 5. A custom pick that would be unreadable is corrected, not
//    shipped: black text on a black background cannot come out.
var badCustom = autoSettings()
badCustom.useStaticColor = true
badCustom.staticColor = "000000"
badCustom.useCustomLineColor = true
badCustom.customLineColor = "000000"
badCustom.useCustomActiveLineColor = true
badCustom.customActiveLineColor = "000000"
let corrected = LyricsColorResolver.resolve(settings: badCustom, original: nil, playerBackground: nil)
check(corrected.line != LyricsColorResolver.black, "unreadable custom line color shipped as-is")
readable(corrected, "corrected custom")

// 6. displayOriginalColors keeps its long-standing behavior: with
//    an original present it is returned untouched (the pass-through
//    depends on this), without one the Eevee palette applies — with
//    the readability guarantee, where the old prefetch path used to
//    ship no colors at all in this case.
var originalSettings = autoSettings()
originalSettings.displayOriginalColors = true
let original = Palette(background: 0xFF40_4040, line: 0xFFB0_B0B0, activeLine: 0xFFFF_FFFF)
check(LyricsColorResolver.resolve(settings: originalSettings, original: original, playerBackground: 0xFF10_1010) == original,
      "displayOriginalColors no longer returns the original colors untouched")
readable(LyricsColorResolver.resolve(settings: originalSettings, original: nil, playerBackground: 0xFF20_1A14),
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

// 8. Hex parsing and the normalization rule keep the old shapes.
check(LyricsColorResolver.parseHex("FF0000") == 0xFFFF_0000, "parseHex RRGGBB")
check(LyricsColorResolver.parseHex("FFF") == 0xFFFF_FFFF, "parseHex RGB")
check(LyricsColorResolver.parseHex("") == nil, "parseHex empty must be nil (was a near-transparent black)")
check(LyricsColorResolver.parseHex("ZZZZZZ") == nil, "parseHex garbage must be nil")
check(LyricsColorResolver.normalized(LyricsColorResolver.black, factor: 0.5) == 0xFF7F_7F7F,
      "normalized black at 0.5 should meet in the middle, as Color.normalized did")
check(LyricsColorResolver.normalized(LyricsColorResolver.white, factor: 0.5) == 0xFF7F_7F7F,
      "normalized white at 0.5 should meet in the middle, as Color.normalized did")

// 9. The appearance accent color as a lyrics color source: as the
//    background it is used verbatim; as the active line it is used
//    verbatim only while it stays readable on the background.
check(LyricsColorResolver.accentARGB(storedRGB: -1) == 0xFF1E_D760,
      "accentARGB: unset accent should fall back to Spotify green")
check(LyricsColorResolver.accentARGB(storedRGB: 0xFF0000) == 0xFFFF_0000,
      "accentARGB: stored RGB should become opaque ARGB")

var accentBackground = autoSettings()
accentBackground.useAccentAsBackground = true
let accentBgPalette = LyricsColorResolver.resolve(
    settings: accentBackground, original: nil, playerBackground: 0xFF30_3030,
    accent: LyricsColorResolver.accentARGB(storedRGB: 0xFF0000))
check(accentBgPalette.background == 0xFFFF_0000, "accent background not used")
readable(accentBgPalette, "accent background")

var accentActive = autoSettings()
accentActive.useStaticColor = true
accentActive.staticColor = "101018"
accentActive.useAccentAsActiveLine = true
let accentActivePalette = LyricsColorResolver.resolve(
    settings: accentActive, original: nil, playerBackground: nil,
    accent: LyricsColorResolver.accentARGB(storedRGB: -1))
check(accentActivePalette.activeLine == 0xFF1E_D760,
      "accent active line should be the accent itself on a dark background")

var accentActiveLight = accentActive
accentActiveLight.staticColor = "FFFFFF"
let accentCorrected = LyricsColorResolver.resolve(
    settings: accentActiveLight, original: nil, playerBackground: nil,
    accent: LyricsColorResolver.accentARGB(storedRGB: -1))
check(accentCorrected.activeLine != 0xFF1E_D760,
      "accent active line on white should be corrected, not shipped unreadable")
readable(accentCorrected, "accent active corrected")

let accentIgnored = LyricsColorResolver.resolve(
    settings: autoSettings(), original: nil, playerBackground: nil,
    accent: LyricsColorResolver.accentARGB(storedRGB: 0xFF0000))
check(accentIgnored.background == LyricsColorResolver.fallbackBackground,
      "accent must have no effect while its toggles are off")

// 10. Delivery-time resolution: the same payload inputs resolved
//     again after a settings change produce the new colors. This is
//     what the prefetch handoff and the saved-lyrics serve rely on —
//     colors are never a property of the stored/fetched payload.
var beforeChange = autoSettings()
beforeChange.useStaticColor = true
beforeChange.staticColor = "203040"
let firstDelivery = LyricsColorResolver.resolve(
    settings: beforeChange, original: nil, playerBackground: nil)
var afterChange = beforeChange
afterChange.staticColor = "E8E0D0"
afterChange.useCustomLineColor = true
afterChange.customLineColor = "202020"
let secondDelivery = LyricsColorResolver.resolve(
    settings: afterChange, original: nil, playerBackground: nil)
check(secondDelivery.background == 0xFFE8_E0D0 && secondDelivery != firstDelivery,
      "re-resolving after a settings change did not produce the new colors")
check(secondDelivery.line == 0xFF20_2020,
      "re-resolving after a settings change did not pick up the new line color")

if failures > 0 {
    print("LyricsColors: \(failures) check(s) failed")
    exit(1)
}
print("LyricsColors: resolver contrast guarantee, custom colors, original-colors compatibility and settings compatibility passed")
