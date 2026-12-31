#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/eevee-oracle-tests.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> [1/3] Running ResolveConfigurationSnapshot test..."
python3 Tests/ResolveConfigurationSnapshot/test.py
python3 Tests/NativeLyricsOfflineCache/test.py

echo "==> [2/3] Compiling and running Swift test suites..."
for main_swift in Tests/*/main.swift; do
    suite_dir="$(dirname "$main_swift")"
    suite_name="$(basename "$suite_dir")"
    bin_path="$TMP_DIR/$suite_name"

    extra_sources=()
    case "$suite_name" in
        HomeFeedFilter)
            extra_sources+=("Sources/EeveeSpotify/Pages/HomeFeedFilter.swift" "Sources/EeveeSpotify/Pages/HomeFeedCapture.swift" "Sources/EeveeSpotify/Pages/HomeShelfPolicy.swift")
            ;;
        HomeRecommendationMatcher)
            extra_sources+=("Sources/EeveeSpotify/Pages/HomeRecommendationMatcher.swift")
            ;;
        LyricsRomanization)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/LyricsRomanization.swift")
            ;;
        NativeOfflineLyricsFormat)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/NativeOfflineLyricsFormat.swift")
            ;;
        NativeOfflineLyricsDatabase)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/NativeOfflineLyricsDatabase.swift")
            ;;
        LyricsProviders)
            lyrics=Sources/EeveeSpotify/Lyrics
            ext=Sources/EeveeSpotify/Shared/Models/Extensions
            extra_sources+=("$lyrics"/Repositories/*.swift "$lyrics"/Models/{Genius,Lrclib,Petit,LrcRed,LiriQo,TTML}/*.swift
                "$lyrics"/Models/{LyricsError,LyricsIdentity,LyricsMatchVerification,LyricsSearchQuery,LyricsLineDto,LyricsRomanizationStatus,LyricsTranslationVerification,LyricsTranslationAlignment,KaraokeLyricsDto,KaraokeLyricsDto+Lyricsfile}.swift
                "$lyrics"/Models/Settings/LyricsOptions.swift "$lyrics"/Protocols/LyricsRepository.swift
                "$lyrics"/{LyricsDownloadHTTP,LyricsRequestGate,LyricsUncensorFill}.swift
                "$ext"/{CharacterSet,Collection,Dictionary}+Extension.swift)
            while IFS= read -r file; do extra_sources+=("$file"); done < <(find Sources/EeveeSpotify/Dependencies/XMLCoder -name '*.swift')
            ;;
        LyricsRequestGate)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/LyricsRequestGate.swift")
            ;;
        LyricsDownloadHTTP)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/LyricsRequestGate.swift"
                "Sources/EeveeSpotify/Lyrics/LyricsDownloadHTTP.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsError.swift"
                # The download context carries the custom view's lyrics.
                "Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsDto.swift")
            ;;
        KaraokeStoreHarvest)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsDto.swift"
                "Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsStore.swift")
            ;;
        KaraokeWordBoundaries)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsDto.swift")
            ;;
        LyricsColors)
            # The single lyrics color decision: contrast guarantee for text colors, custom colors,
            # original-colors compatibility, settings backward compatibility.
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/LyricsColorResolver.swift"
                "Sources/EeveeSpotify/Lyrics/Models/Settings/LyricsColorOptions.swift")
            ;;
        LyricsTaskState)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/LyricsTaskState.swift")
            ;;
        CascadeMerger)
            models=Sources/EeveeSpotify/Lyrics/Models
            extra_sources+=("$models"/{CascadeMerger,CascadeLyrics,CascadeLyrics+Adapters,KaraokeLyricsDto,LyricsLineDto,LyricsTranslationDto,LyricsRomanizationStatus}.swift
                "$models"/Settings/LyricsSource.swift)
            ;;
        LyricsRetryLimit)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/LyricsRetryLimit.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsError.swift")
            ;;
        LyricsNotFoundStore)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/LyricsNotFoundStore.swift"
                "Sources/EeveeSpotify/Lyrics/Models/Settings/LyricsSource.swift")
            ;;
        TrackMetadataCapture)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/TrackMetadataCapture.swift")
            ;;
        LyricsfileKaraoke)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsDto.swift"
                "Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsDto+Lyricsfile.swift")
            ;;
        LyricsMatchVerification)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/LyricsIdentity.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsMatchVerification.swift")
            ;;
        LyricsTranslationVerification)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/LyricsTranslationDto.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsTranslationVerification.swift")
            ;;
        LyricsTranslationAlignment)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/LyricsTranslationDto.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsTranslationVerification.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsTranslationAlignment.swift")
            ;;
        OfflineLyricsStore)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/OfflineLyricsStore.swift"
                "Sources/EeveeSpotify/Lyrics/Models/LyricsIdentity.swift"
                "Sources/EeveeSpotify/Lyrics/Models/Settings/LyricsOptions.swift"
                "Sources/EeveeSpotify/Lyrics/Models/KaraokeLyricsDto.swift")
            ;;
        OfflineLyricsDownloader)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/OfflineLyricsDownloader.swift"
                "Sources/EeveeSpotify/Lyrics/LyricsForegroundExecution.swift"
                "Sources/EeveeSpotify/Lyrics/LyricsRequestGate.swift"
                "Sources/EeveeSpotify/Lyrics/LyricsNotFoundStore.swift")
            ;;
        NativeLyricsMetadata)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/NativeLyricsMetadata.swift")
            ;;
        NativeLyricsCard)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/NativeLyricsCard.swift")
            ;;
        BrowsitaSectionStripper)
            extra_sources+=("Sources/EeveeSpotify/Premium/Helpers/BrowsitaSectionStripper.swift")
            ;;
        URLAdClassification)
            extra_sources+=("Sources/EeveeSpotify/Shared/Models/Extensions/URL+Extension.swift")
            ;;
        ServerSidedFeaturePolicy)
            extra_sources+=("Sources/EeveeSpotify/Premium/Helpers/ServerSidedFeaturePolicy.swift")
            ;;
        StockTabs)
            extra_sources+=("Sources/EeveeSpotify/LiquidGlass/StockTabs.swift")
            ;;
        GlassTabSelection)
            extra_sources+=("Sources/EeveeSpotify/LiquidGlass/GlassTabSelection.swift")
            ;;
        SettingsBackup)
            extra_sources+=("Sources/EeveeSpotify/Settings/Models/SettingsBackup.swift")
            ;;
        BundledConfigurationPolicy)
            extra_sources+=("Sources/EeveeSpotify/Premium/Helpers/BundledConfigurationPolicy.swift")
            ;;
        TTMLWordParser)
            extra_sources+=("Sources/EeveeSpotify/Lyrics/Models/TTML/TTMLWordParser.swift"
                "Sources/EeveeSpotify/Lyrics/Models/TTML/NeteaseYrcParser.swift")
            ;;
        VersionHookTarget)
            extra_sources+=("Sources/EeveeSpotify/Shared/Models/VersionHookTarget.swift")
            ;;
    esac

    if [ "${#extra_sources[@]}" -gt 0 ]; then
        swiftc -module-name "${suite_name}Suite" "${extra_sources[@]}" "$main_swift" -o "$bin_path"
    else
        swiftc -module-name "${suite_name}Suite" "$main_swift" -o "$bin_path"
    fi
    "$bin_path"
done

if [ -f "patched.ipa" ]; then
    echo "==> [3/3] Running offline Oracle IPA audit against patched.ipa..."
    python3 Scripts/oracle-audit-ipa.py "$@" patched.ipa
else
    echo "==> [3/3] Skipping offline Oracle IPA audit (patched.ipa not found)"
fi

echo "==> All Oracle tests and audits passed!"
