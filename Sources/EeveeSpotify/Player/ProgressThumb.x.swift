import Orion
import PhotosUI
import SwiftUI
import UIKit

// Spotify ships themed scrubber knobs for its now playing easter eggs (images in the app's own
// asset catalog, shown only on a handful of tracks behind ios-feature-nowplaying.*_easter_egg
// flags). This puts the chosen one on the progress bar for every track, in both the classic
// slider (ProgressBar.Slider) and the new one (SliderNowPlaying); both are UISlider subclasses.
// The images are looked up by name in Spotify's bundle at run time, nothing is bundled here.
// The user can also add their own pictures; those are kept as small PNGs in Application Support.

struct ProgressThumbClassicGroup: HookGroup {}
struct ProgressThumbNewGroup: HookGroup {}

class ProgressThumbClassicHook: ClassHook<UISlider> {
    typealias Group = ProgressThumbClassicGroup
    static let targetName = "_TtCO17NowPlaying_ECMKit11ProgressBar6Slider"

    func layoutSubviews() {
        orig.layoutSubviews()
        ProgressThumb.apply(to: target)
    }

    /// The player's view leaves the window while it's closed and comes back on open without a
    /// new layout pass until playback moves the knob, so the knob is set as soon as it's back.
    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard target.window != nil else { return }
        ProgressThumb.apply(to: target)
    }

    func setThumbImage(_ image: UIImage?, forState state: UIControl.State) {
        orig.setThumbImage(ProgressThumb.substitute(image, state: state, on: target), forState: state)
    }
}

class ProgressThumbNewHook: ClassHook<UISlider> {
    typealias Group = ProgressThumbNewGroup
    static let targetName = "_TtC17NowPlaying_ECMKit16SliderNowPlaying"

    func layoutSubviews() {
        orig.layoutSubviews()
        ProgressThumb.apply(to: target)
    }

    /// The player's view leaves the window while it's closed and comes back on open without a
    /// new layout pass until playback moves the knob, so the knob is set as soon as it's back.
    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard target.window != nil else { return }
        ProgressThumb.apply(to: target)
    }

    func setThumbImage(_ image: UIImage?, forState state: UIControl.State) {
        orig.setThumbImage(ProgressThumb.substitute(image, state: state, on: target), forState: state)
    }
}

func activateProgressThumb() {
    var hooked = [String]()
    if NSClassFromString(ProgressThumbClassicHook.targetName) != nil {
        ProgressThumbClassicGroup().activate()
        hooked.append("classic")
    }
    if NSClassFromString(ProgressThumbNewHook.targetName) != nil {
        ProgressThumbNewGroup().activate()
        hooked.append("new")
    }
    let available = ProgressThumb.options.filter { ProgressThumb.image($0.asset) != nil }.map(\.asset)
    writeDebugLog("[ProgressThumb] sliders \(hooked), images \(available), chosen \(ProgressThumb.current ?? "none")")
}

enum ProgressThumb {
    struct Option: Hashable {
        let asset: String
        let title: String
    }

    /// Asset names as they are in Spotify's catalog; titles are what the settings list shows.
    static let options: [Option] = [
        Option(asset: "star", title: "Star"),
        Option(asset: "wicked", title: "Wicked"),
        Option(asset: "wednesday", title: "Wednesday"),
        Option(asset: "sanrio", title: "Sanrio"),
        Option(asset: "sanremo", title: "Sanremo"),
        Option(asset: "luma", title: "Luma"),
        Option(asset: "soccer_ball", title: "World Cup"),
        Option(asset: "demogorgon", title: "Demogorgon"),
    ]

    /// The chosen asset; read once, then kept in step by the settings page so it applies live.
    static var current: String? = UserDefaults.playerExtrasOptions.progressThumb {
        didSet { refreshVisible() }
    }

    private static var cache = [String: UIImage]()

    static func image(_ asset: String) -> UIImage? {
        if let image = cache[asset] { return image }
        let image: UIImage?
        if asset.hasPrefix(customPrefix) {
            let url = customDirectory.appendingPathComponent(String(asset.dropFirst(customPrefix.count)) + ".png")
            image = (try? Data(contentsOf: url)).flatMap { UIImage(data: $0, scale: 3) }
        } else {
            image = UIImage(named: asset, in: .main, compatibleWith: nil)
        }
        guard let image else { return nil }
        cache[asset] = image
        return image
    }

    // MARK: Own pictures

    static let customPrefix = "custom:"

    private static let customDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("EeveeProgressThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// The user's pictures, oldest first.
    static func customIDs() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: customDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == "png" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return a < b
            }
            .map { customPrefix + $0.deletingPathExtension().lastPathComponent }
    }

    /// Square, 30 pt at 3x like Spotify's knobs. A photo becomes a circle; a picture with
    /// transparency (a sticker or a cut-out) keeps its own shape and is only fitted.
    static func addCustom(_ source: UIImage) -> String? {
        let side: CGFloat = 30
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let transparent = hasTransparency(source)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let size = source.size
            let rect: CGRect
            if transparent {
                let scale = min(side / size.width, side / size.height)
                let fitted = CGSize(width: size.width * scale, height: size.height * scale)
                rect = CGRect(x: (side - fitted.width) / 2, y: (side - fitted.height) / 2, width: fitted.width, height: fitted.height)
            } else {
                let scale = max(side / size.width, side / size.height)
                let filled = CGSize(width: size.width * scale, height: size.height * scale)
                rect = CGRect(x: (side - filled.width) / 2, y: (side - filled.height) / 2, width: filled.width, height: filled.height)
                UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).addClip()
            }
            source.draw(in: rect)
        }
        guard let data = image.pngData() else { return nil }
        let name = UUID().uuidString
        do {
            try data.write(to: customDirectory.appendingPathComponent(name + ".png"), options: .atomic)
        } catch {
            writeDebugLog("[ProgressThumb] saving a picture failed \(error)")
            return nil
        }
        return customPrefix + name
    }

    /// Any emoji (or other character) drawn large on a transparent square, then stored like a
    /// picture with transparency, so it keeps its own shape on the bar.
    static func addEmoji(_ text: String) -> String? {
        guard let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        let side: CGFloat = 120
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let string = NSAttributedString(string: String(first), attributes: [.font: UIFont.systemFont(ofSize: side * 0.82)])
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let bounds = string.boundingRect(with: CGSize(width: side * 2, height: side * 2), options: [.usesLineFragmentOrigin], context: nil)
            string.draw(at: CGPoint(x: (side - bounds.width) / 2, y: (side - bounds.height) / 2))
        }
        return addCustom(image)
    }

    /// Asks for an emoji in an alert; the text field opens the keyboard, where the emoji key is.
    static func askEmoji(_ completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: "player_progress_thumb_emoji".localized,
                                      message: "player_progress_thumb_emoji_message".localized, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "🙂"
            field.textAlignment = .center
            field.font = .systemFont(ofSize: 28)
        }
        alert.addAction(UIAlertAction(title: "Cancel".uiKitLocalized, style: .cancel))
        alert.addAction(UIAlertAction(title: "OK".uiKitLocalized, style: .default) { [weak alert] _ in
            guard let text = alert?.textFields?.first?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            completion(text)
        })
        topController()?.present(alert, animated: true)
    }

    static func removeCustom(_ id: String) {
        guard id.hasPrefix(customPrefix) else { return }
        try? FileManager.default.removeItem(at: customDirectory.appendingPathComponent(String(id.dropFirst(customPrefix.count)) + ".png"))
        cache[id] = nil
    }

    private static func hasTransparency(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        // An alpha channel alone says little (screenshots carry one); look for see-through pixels.
        let side = 24
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        let clear = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] < 200 }.count
        return clear > side * side / 20
    }

    /// Shows the system photo picker over whatever is on screen and hands back the picture.
    static func pickPhoto(_ completion: @escaping (UIImage) -> Void) {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = PickerDelegate(completion: completion)
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &pickerKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        topController()?.present(picker, animated: true)
    }

    private static var pickerKey: UInt8 = 0

    /// Whatever is on top of the key window, so the picker opens over the settings sheet.
    private static func topController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    private final class PickerDelegate: NSObject, PHPickerViewControllerDelegate {
        let completion: (UIImage) -> Void
        init(completion: @escaping (UIImage) -> Void) { self.completion = completion }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
            let completion = completion
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async { completion(image) }
            }
        }
    }

    private static var ours: UIImage? { current.flatMap(image) }

    private static var originalsKey: UInt8 = 0
    private static var applying = false

    /// Spotify's own knob images per state, kept so "Off" can put them back.
    private static func originals(_ slider: UISlider) -> NSMutableDictionary {
        if let dictionary = objc_getAssociatedObject(slider, &originalsKey) as? NSMutableDictionary { return dictionary }
        let dictionary = NSMutableDictionary()
        objc_setAssociatedObject(slider, &originalsKey, dictionary, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return dictionary
    }

    /// Spotify setting its knob: remember its image and pass ours instead while one is chosen.
    static func substitute(_ image: UIImage?, state: UIControl.State, on slider: UISlider) -> UIImage? {
        if applying { return image }
        originals(slider)[NSNumber(value: state.rawValue)] = image ?? NSNull()
        // Only once the slider is known to be in the full player, never in the mini player.
        return place(of: slider) == .player ? (ours ?? image) : image
    }

    private enum Place: Int { case unknown, player, miniPlayer }
    private static var placeKey: UInt8 = 0
    private static var appliedKey: UInt8 = 0

    /// Where the slider lives. The mini player's thin line uses the same slider classes, and
    /// a knob there pokes out of the bar, so it keeps Spotify's own.
    private static func place(of slider: UISlider) -> Place {
        if let raw = objc_getAssociatedObject(slider, &placeKey) as? Int, let place = Place(rawValue: raw) { return place }
        guard slider.window != nil else { return .unknown }
        var view: UIView? = slider.superview
        var place = Place.player
        while let current = view {
            let name = NSStringFromClass(type(of: current))
            if name.contains("NowPlaying_BarImpl") || name.contains("NowPlayingBar") {
                place = .miniPlayer
                break
            }
            view = current.superview
        }
        if place == .player, let controller = slider.eeveeNearestController,
           NSStringFromClass(type(of: controller)).contains("NowPlaying_BarImpl") {
            place = .miniPlayer
        }
        objc_setAssociatedObject(slider, &placeKey, place.rawValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return place
    }

    static func apply(to slider: UISlider) {
        let place = place(of: slider)
        if place == .unknown { return }
        if let ours, place == .player {
            guard (objc_getAssociatedObject(slider, &appliedKey) as? UIImage) !== ours else { return }
            objc_setAssociatedObject(slider, &appliedKey, ours, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            let saved = originals(slider)
            for state in [UIControl.State.normal, .highlighted] where saved[NSNumber(value: state.rawValue)] == nil {
                saved[NSNumber(value: state.rawValue)] = slider.thumbImage(for: state) ?? NSNull()
            }
            set(ours, on: slider, states: [.normal, .highlighted])
        } else {
            objc_setAssociatedObject(slider, &appliedKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            let saved = originals(slider)
            guard saved.count > 0 else { return }
            applying = true
            for case let (key as NSNumber, value) in saved {
                slider.setThumbImage(value as? UIImage, for: UIControl.State(rawValue: key.uintValue))
            }
            applying = false
            saved.removeAllObjects()
        }
    }

    private static func set(_ image: UIImage, on slider: UISlider, states: [UIControl.State]) {
        applying = true
        states.forEach { slider.setThumbImage(image, for: $0) }
        applying = false
    }

    private static func refreshVisible() {
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { visit(window) }
        }
    }

    private static func visit(_ view: UIView) {
        if let slider = view as? UISlider,
           let name = NSStringFromClass(type(of: slider)) as String?,
           name == ProgressThumbClassicHook.targetName || name == ProgressThumbNewHook.targetName {
            apply(to: slider)
        }
        view.subviews.forEach(visit)
    }
}

// MARK: Settings

struct ProgressThumbSettingsView: View {
    @State private var chosen = UserDefaults.playerExtrasOptions.progressThumb
    @State private var custom = ProgressThumb.customIDs()
    private let available = ProgressThumb.options.filter { ProgressThumb.image($0.asset) != nil }

    var body: some View {
        List {
            Section(footer: Text("player_progress_thumb_footer".localized)) {
                row(nil, title: "player_progress_thumb_off".localized)
                ForEach(available, id: \.self) { row($0.asset, title: $0.title) }
            }

            Section(header: Text("player_progress_thumb_own".localized), footer: Text("player_progress_thumb_own_footer".localized)) {
                ForEach(Array(custom.enumerated()), id: \.element) { index, id in
                    row(id, title: "player_progress_thumb_photo".localizeWithFormat(index + 1))
                }
                .onDelete { offsets in
                    for id in offsets.map({ custom[$0] }) {
                        if chosen == id { chosen = nil }
                        ProgressThumb.removeCustom(id)
                    }
                    custom = ProgressThumb.customIDs()
                }
                Button {
                    ProgressThumb.pickPhoto { image in
                        guard let id = ProgressThumb.addCustom(image) else { return }
                        custom = ProgressThumb.customIDs()
                        withAnimation(.easeInOut(duration: 0.2)) { chosen = id }
                    }
                } label: {
                    SettingsLabel(title: "player_progress_thumb_add".localized, icon: "photo.badge.plus", color: .blue)
                }
                Button {
                    ProgressThumb.askEmoji { text in
                        guard let id = ProgressThumb.addEmoji(text) else { return }
                        custom = ProgressThumb.customIDs()
                        withAnimation(.easeInOut(duration: 0.2)) { chosen = id }
                    }
                } label: {
                    SettingsLabel(title: "player_progress_thumb_emoji".localized, icon: "face.smiling.inverse", color: .orange)
                }
            }
            SpacerView()
        }
        .eeveeSettingsStyle()
        .onChange(of: chosen) { value in
            var extras = UserDefaults.playerExtrasOptions
            extras.progressThumb = value
            UserDefaults.playerExtrasOptions = extras
            ProgressThumb.current = value
        }
    }

    private func row(_ asset: String?, title: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { chosen = asset }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).foregroundColor(.primary)
                    Spacer()
                    if chosen == asset {
                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundColor(EeveeTheme.accent)
                    }
                }
                ProgressThumbPreview(image: asset.flatMap(ProgressThumb.image))
            }
            .padding(.vertical, 6)
        }
    }
}

/// A small progress bar with the knob at 40 %, the way it looks in the player.
struct ProgressThumbPreview: View {
    let image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            let x = geometry.size.width * 0.4
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.2)).frame(height: 4)
                Capsule().fill(Color.primary).frame(width: x, height: 4)
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 30, height: 30)
                    } else {
                        Circle().fill(Color.primary).frame(width: 12, height: 12)
                    }
                }
                .position(x: x, y: geometry.size.height / 2)
            }
        }
        .frame(height: 32)
    }
}

private extension UIView {
    var eeveeNearestController: UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
