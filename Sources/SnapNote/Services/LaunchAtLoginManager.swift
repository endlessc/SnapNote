import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement

@MainActor
enum LaunchAtLoginManager {
    static var isEnabled: Bool {
        if SMAppService.mainApp.status == .enabled {
            return true
        }
        return FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
    }

    /// Detects whether the app was auto-launched at macOS login rather than manually opened by the user.
    static func wasLaunchedAtLogin() -> Bool {
        if CommandLine.arguments.contains("--background") {
            return true
        }
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == kAEOpenApplication,
           let prop = event.paramDescriptor(forKeyword: keyAEPropData),
           prop.enumCodeValue == keyAELaunchedAsLogInItem {
            return true
        }
        return false
    }

    /// Uses native SMAppService first; falls back to user LaunchAgent plist when running an ad-hoc personal build
    /// if SMAppService declines registration.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        if enabled {
            do {
                try SMAppService.mainApp.register()
                removeFallbackLaunchAgent()
                return true
            } catch {
                return installFallbackLaunchAgent()
            }
        } else {
            try? SMAppService.mainApp.unregister()
            removeFallbackLaunchAgent()
            return true
        }
    }

    private static var launchAgentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.chenzhao.SnapNote.plist")
    }

    private static func installFallbackLaunchAgent() -> Bool {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else { return false }
        let executablePath = Bundle.main.executablePath ?? "\(bundlePath)/Contents/MacOS/SnapNote"

        let plist: [String: Any] = [
            "Label": "com.chenzhao.SnapNote",
            "ProgramArguments": [executablePath, "--background"],
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        do {
            let dir = launchAgentPlistURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentPlistURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func removeFallbackLaunchAgent() {
        try? FileManager.default.removeItem(at: launchAgentPlistURL)
    }
}
