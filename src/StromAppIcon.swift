import AppKit
import Foundation

/// The three icons of the program: the main one, a dark one (for the light macOS theme)
/// and a light one (for the dark macOS theme).
enum AppIconStyle: String, CaseIterable, Identifiable {
    case main, dark, light
    var id: String { rawValue }
    func title(_ language: String) -> String {
        switch self {
        case .main: tr("Основной", language)
        case .dark: tr("Тёмный", language)
        case .light: tr("Светлый", language)
        }
    }
    var image: NSImage? {
        let name: String
        switch self { case .main: name = "AppIconMain"; case .dark: name = "AppIconDark"; case .light: name = "AppIconLight" }
        return Bundle.main.url(forResource: name, withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    }
}

/// What the Dock shows: the same as the Desktop (it changes with it), or one icon that never changes.
enum DockIconChoice: String, CaseIterable, Identifiable {
    case follow, main, dark, light
    var id: String { rawValue }
    var fixed: AppIconStyle? { AppIconStyle(rawValue: rawValue) }
}

/// Which icon is due. Pure, so it can be checked by a table.
enum AppIconPlan {
    /// Automatic: from 12:00 to 16:00 the main icon; otherwise the dark icon on the light macOS theme
    /// and the light icon on the dark macOS theme, so the icon stands out from the screen.
    static func style(auto: Bool, chosen: AppIconStyle, hour: Int, systemIsDark: Bool) -> AppIconStyle {
        guard auto else { return chosen }
        if (12..<16).contains(hour) { return .main }
        return systemIsDark ? .light : .dark
    }
}

/// Keeps the icon of the app right: the file icon (Finder), the Desktop launcher and the Dock icon.
/// It looks again at start, when the macOS theme changes, every minute (for the hour), after sleep and when a setting changes.
@MainActor
final class AppIconController: ObservableObject {
    static let shared = AppIconController()
    static let autoKey = "appIconAuto", styleKey = "appIconStyle", dockKey = "dockIconChoice"
    nonisolated static let launcherID = "ch.oskarreus.strom.launcher"

    @Published private(set) var current: AppIconStyle = .main
    @Published private(set) var desktopLauncherExists = false
    @Published private(set) var checkingDesktopLauncher = false
    private var timer: Timer?
    private var fileStyle: AppIconStyle?
    private var dockStyle: AppIconStyle?
    private var launcherStyle: AppIconStyle?
    private var started = false

    var auto: Bool { UserDefaults.standard.bool(forKey: Self.autoKey) }
    var chosen: AppIconStyle { AppIconStyle(rawValue: UserDefaults.standard.string(forKey: Self.styleKey) ?? "") ?? .main }
    var dockChoice: DockIconChoice { DockIconChoice(rawValue: UserDefaults.standard.string(forKey: Self.dockKey) ?? "") ?? .follow }
    /// The macOS setting itself, not the look of this app's window.
    static var systemIsDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
    var due: AppIconStyle { AppIconPlan.style(auto: auto, chosen: chosen, hour: Calendar.current.component(.hour, from: Date()), systemIsDark: Self.systemIsDark) }

    func start() {
        guard !started else { return }
        started = true
        apply()
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            // The setting is written a moment after the notice.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { self?.apply() } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    /// Sets what is due now. Does nothing for an icon that did not change.
    func apply() {
        let style = due
        if current != style { current = style }
        let dock = dockChoice.fixed ?? style
        if dock != dockStyle, let image = dock.image {
            NSApp.applicationIconImage = image
            dockStyle = dock
        }
        if style != fileStyle, let image = style.image {
            // A Finder icon of the app itself (this can fail without write access to the app folder; then it is simply skipped).
            if NSWorkspace.shared.setIcon(image, forFile: Bundle.main.bundleURL.path, options: []) { fileStyle = style }
        }
        if style != launcherStyle { refreshDesktopLauncher() }
    }

    // MARK: Desktop

    /// The launcher on the Desktop: a tiny real app (an alias would wear the arrow) that opens STRÖM.
    nonisolated private static func findDesktopLauncher() -> URL? {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: desktop.path) else { return nil }
        for name in names where name.precomposedStringWithCanonicalMapping.hasPrefix("STRÖM") && name.hasSuffix(".app") {
            let url = desktop.appendingPathComponent(name)
            if let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")), info["CFBundleIdentifier"] as? String == Self.launcherID { return url }
        }
        return nil
    }
    private func desktopLauncherURL() -> URL? { Self.findDesktopLauncher() }

    /// iCloud may wait while listing Desktop. Keep that wait out of window creation and settings.
    func refreshDesktopLauncher() {
        guard !checkingDesktopLauncher else { return }
        checkingDesktopLauncher = true
        Task {
            let launcher = await Task.detached(priority: .utility) { Self.findDesktopLauncher() }.value
            desktopLauncherExists = launcher != nil
            checkingDesktopLauncher = false
            let style = due
            if style != launcherStyle, let image = style.image, let launcher,
               NSWorkspace.shared.setIcon(image, forFile: launcher.path, options: []) {
                launcherStyle = style
            }
        }
    }

    func createDesktopLauncher() throws {
        if desktopLauncherURL() != nil { return }
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        var target = desktop.appendingPathComponent("STRÖM.app"); var suffix = 2
        while FileManager.default.fileExists(atPath: target.path) { target = desktop.appendingPathComponent("STRÖM \(suffix).app"); suffix += 1 }
        let macOS = target.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let script = macOS.appendingPathComponent("launch")
        try "#!/bin/sh\nexec /usr/bin/open -b ch.oskarreus.strom\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let plist: [String: Any] = ["CFBundleExecutable": "launch", "CFBundleIdentifier": Self.launcherID, "CFBundleName": "STRÖM", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0", "LSUIElement": true]
        try (plist as NSDictionary).write(to: target.appendingPathComponent("Contents/Info.plist"))
        launcherStyle = nil
        apply()
    }

    /// Moves only the launcher to the Trash. The real program is never touched.
    func removeDesktopLauncher() {
        guard let url = desktopLauncherURL() else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        launcherStyle = nil
        refreshDesktopLauncher()
    }
}
