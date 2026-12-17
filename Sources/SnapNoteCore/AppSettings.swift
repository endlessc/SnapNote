import Foundation
import Carbon.HIToolbox

public enum NoteTheme: CaseIterable, Sendable {
    case cream, fog, graphite
}

public enum AppearanceMode: String, CaseIterable, Codable, Identifiable {
    case system
    case light
    case fog
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "暖白茶棕"
        case .fog: return "雾白靛蓝"
        case .dark: return "墨灰薄荷绿"
        }
    }

    // Keep the persisted system/light/dark raw values from previous releases.
    public func theme(systemIsDark: Bool) -> NoteTheme {
        switch self {
        case .system: return systemIsDark ? .graphite : .cream
        case .light: return .cream
        case .fog: return .fog
        case .dark: return .graphite
        }
    }
}

public struct HotKeyCombo: Equatable, Codable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public static let defaultCombo = HotKeyCombo(
        keyCode: UInt32(kVK_ANSI_N),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public var displayString: String {
        var parts = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyLabel(for: keyCode)
        return parts
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        default: return "#\(keyCode)"
        }
    }

    /// Known global shortcuts occupied on macOS / user's common utilities
    public static let knownConflicts: [String: String] = [
        "⌘Space": "macOS Spotlight 搜索",
        "⌥⌘Space": "Finder 搜索窗口",
        "⌥Space": "Alfred 5 主入口",
        "⌃Space": "输入法切换",
        "⌃⌥Space": "输入法切换",
        "⌥A": "Easydict 输入翻译",
        "⌥D": "Easydict 划词翻译",
        "⌥S": "Easydict 截图翻译",
        "⌥F": "Easydict 迷你窗口",
        "⌥⇧S": "Easydict 截图 OCR",
        "⌃F1": "PixPin 截图",
        "⇧⌘V": "Paste 剪贴板历史",
        "⇧⌘3": "系统全屏截图",
        "⇧⌘4": "系统区域截图",
        "⇧⌘5": "系统录屏/截图"
    ]

    public var conflictDescription: String? {
        Self.knownConflicts[displayString]
    }
}

public struct SavedWindowFrame: Codable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let defaultSize = CGSize(width: 420, height: 520)

    public init(rect: CGRect) {
        self.x = rect.origin.x
        self.y = rect.origin.y
        self.width = rect.size.width
        self.height = rect.size.height
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let defaultObsidianLeledeDir: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Mobile Documents/iCloud~md~obsidian/Documents/lelede/便签"
    }()

    public static let presetLememoDir: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Mobile Documents/iCloud~md~obsidian/Documents/lememo/便签"
    }()

    public static let presetLocalDir: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Documents/SnapNote"
    }()

    private enum Keys {
        static let storageDirectoryPath = "snapnote.storageDirectoryPath"
        static let hotkeyKeyCode = "snapnote.hotkeyKeyCode"
        static let hotkeyModifiers = "snapnote.hotkeyModifiers"
        static let legacyPinnedFilenames = "snapnote.pinnedFilenames"
        static let legacyLastOpenedFilename = "snapnote.lastOpenedFilename"
        static let pinnedByDirectory = "snapnote.pinnedByDirectory"
        static let lastOpenedByDirectory = "snapnote.lastOpenedByDirectory"
        static let appearanceMode = "snapnote.appearanceMode"
        static let fontSize = "snapnote.fontSize"
        static let smartInput = "snapnote.smartInput"
        static let startInJournal = "snapnote.startInJournal"
        static let launchAtLogin = "snapnote.launchAtLogin"
        static let focusFrame = "snapnote.focusFrame"
        static let savedWindowFrame = "snapnote.savedWindowFrame"
        static let didInitializeLaunchAtLogin = "snapnote.didInitializeLaunchAtLogin"
    }

    private let defaults: UserDefaults

    private var pinnedByDirectory: [String: [String]] = [:]
    private var lastOpenedByDirectory: [String: String] = [:]
    private var isSyncingDirectoryState = false

    @Published public var storageDirectoryPath: String {
        didSet {
            defaults.set(storageDirectoryPath, forKey: Keys.storageDirectoryPath)
            syncCurrentDirectoryPublishedState()
        }
    }

    @Published public var hotkey: HotKeyCombo {
        didSet {
            defaults.set(Int(hotkey.keyCode), forKey: Keys.hotkeyKeyCode)
            defaults.set(Int(hotkey.carbonModifiers), forKey: Keys.hotkeyModifiers)
        }
    }

    /// Pinned filenames scoped to the current storage directory.
    @Published public var pinnedFilenames: [String] {
        didSet {
            guard !isSyncingDirectoryState else { return }
            pinnedByDirectory[currentDirectoryKey] = pinnedFilenames
            defaults.set(pinnedByDirectory, forKey: Keys.pinnedByDirectory)
        }
    }

    /// Last opened filename scoped to the current storage directory.
    @Published public var lastOpenedFilename: String? {
        didSet {
            guard !isSyncingDirectoryState else { return }
            if let lastOpenedFilename {
                lastOpenedByDirectory[currentDirectoryKey] = lastOpenedFilename
            } else {
                lastOpenedByDirectory.removeValue(forKey: currentDirectoryKey)
            }
            defaults.set(lastOpenedByDirectory, forKey: Keys.lastOpenedByDirectory)
        }
    }

    @Published public var appearanceMode: AppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode) }
    }

    @Published public var fontSize: CGFloat {
        didSet { defaults.set(Double(fontSize), forKey: Keys.fontSize) }
    }

    @Published public var smartInput: Bool {
        didSet { defaults.set(smartInput, forKey: Keys.smartInput) }
    }

    @Published public var startInJournal: Bool {
        didSet { defaults.set(startInJournal, forKey: Keys.startInJournal) }
    }

    @Published public var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: Keys.launchAtLogin) }
    }

    public var didInitializeLaunchAtLogin: Bool {
        get { defaults.bool(forKey: Keys.didInitializeLaunchAtLogin) }
        set { defaults.set(newValue, forKey: Keys.didInitializeLaunchAtLogin) }
    }

    public var focusFrame: SavedWindowFrame? {
        get {
            guard let data = defaults.data(forKey: Keys.focusFrame) else { return nil }
            return try? JSONDecoder().decode(SavedWindowFrame.self, from: data)
        }
        set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Keys.focusFrame)
        }
    }

    public var savedWindowFrame: SavedWindowFrame? {
        get {
            guard let data = defaults.data(forKey: Keys.savedWindowFrame) else { return nil }
            return try? JSONDecoder().decode(SavedWindowFrame.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.savedWindowFrame)
            } else {
                defaults.removeObject(forKey: Keys.savedWindowFrame)
            }
        }
    }

    public var storageDirectoryURL: URL {
        Self.normalizedDirectoryURL(for: storageDirectoryPath)
    }

    public var currentDirectoryKey: String {
        storageDirectoryURL.path
    }

    public static func normalizedDirectoryURL(for path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    public var displayStoragePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if storageDirectoryPath.hasPrefix(home) {
            return "~" + storageDirectoryPath.dropFirst(home.count)
        }
        return storageDirectoryPath
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let initialPath = defaults.string(forKey: Keys.storageDirectoryPath) ?? Self.defaultObsidianLeledeDir
        let initialKey = Self.normalizedDirectoryURL(for: initialPath).path

        var loadedPins = (defaults.dictionary(forKey: Keys.pinnedByDirectory) as? [String: [String]]) ?? [:]
        if loadedPins.isEmpty, let legacyPins = defaults.stringArray(forKey: Keys.legacyPinnedFilenames), !legacyPins.isEmpty {
            loadedPins[initialKey] = legacyPins
            defaults.set(loadedPins, forKey: Keys.pinnedByDirectory)
        }

        var loadedLast = (defaults.dictionary(forKey: Keys.lastOpenedByDirectory) as? [String: String]) ?? [:]
        if loadedLast.isEmpty, let legacyLast = defaults.string(forKey: Keys.legacyLastOpenedFilename) {
            loadedLast[initialKey] = legacyLast
            defaults.set(loadedLast, forKey: Keys.lastOpenedByDirectory)
        }

        self.pinnedByDirectory = loadedPins
        self.lastOpenedByDirectory = loadedLast
        self.storageDirectoryPath = initialPath
        self.pinnedFilenames = loadedPins[initialKey] ?? []
        self.lastOpenedFilename = loadedLast[initialKey]

        if defaults.object(forKey: Keys.hotkeyKeyCode) != nil && defaults.object(forKey: Keys.hotkeyModifiers) != nil {
            self.hotkey = HotKeyCombo(
                keyCode: UInt32(defaults.integer(forKey: Keys.hotkeyKeyCode)),
                carbonModifiers: UInt32(defaults.integer(forKey: Keys.hotkeyModifiers))
            )
        } else {
            self.hotkey = .defaultCombo
        }

        if let raw = defaults.string(forKey: Keys.appearanceMode), let mode = AppearanceMode(rawValue: raw) {
            self.appearanceMode = mode
        } else {
            self.appearanceMode = .system
        }

        self.smartInput = defaults.object(forKey: Keys.smartInput) as? Bool ?? true
        self.startInJournal = defaults.bool(forKey: Keys.startInJournal)
        let storedFont = defaults.double(forKey: Keys.fontSize)
        self.fontSize = storedFont > 0 ? CGFloat(storedFont) : 15

        if defaults.object(forKey: Keys.launchAtLogin) != nil {
            self.launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        } else {
            self.launchAtLogin = true
        }
    }

    private func syncCurrentDirectoryPublishedState() {
        isSyncingDirectoryState = true
        defer { isSyncingDirectoryState = false }
        let key = currentDirectoryKey
        pinnedFilenames = pinnedByDirectory[key] ?? []
        lastOpenedFilename = lastOpenedByDirectory[key]
    }

    public func isPinned(filename: String) -> Bool {
        pinnedFilenames.contains(filename)
    }

    public func togglePin(filename: String) {
        if let idx = pinnedFilenames.firstIndex(of: filename) {
            pinnedFilenames.remove(at: idx)
        } else {
            pinnedFilenames.insert(filename, at: 0)
        }
    }

    public func removePin(filename: String) {
        pinnedFilenames.removeAll { $0 == filename }
    }
}
