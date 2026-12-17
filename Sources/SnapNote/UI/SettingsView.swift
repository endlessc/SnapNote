import SwiftUI
import AppKit
import Carbon.HIToolbox
import SnapNoteCore

@MainActor
final class HotKeyRecorderState: ObservableObject {
    static let shared = HotKeyRecorderState()
    @Published var isRecording: Bool = false
}

struct SettingsView: View {
    @ObservedObject var noteStore: NoteStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiState: PanelUIState
    @ObservedObject private var recorder = HotKeyRecorderState.shared

    let onHotkeyChanged: (HotKeyCombo) -> Bool
    let onClose: () -> Void

    @Environment(\.noteTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var recorderMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("SnapNote 偏好设置")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    stopRecording()
                    onClose()
                } label: {
                    Text("完成")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5)
                        .background(theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .frame(height: NoteChrome.headerHeight(compact: false))
            .background(WindowDragArea())
            separator

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    appearanceSection
                    separator
                    journalSection
                    separator
                    hotkeySection
                    separator
                    storageSection
                    separator
                    launchAtLogin
                    separator
                    shortcutsSection
                }
                .padding(16)
            }
        }
        .foregroundStyle(theme.ink)
        .background(theme.paper)
        .onAppear {
            settings.launchAtLogin = LaunchAtLoginManager.isEnabled
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var separator: some View {
        theme.line.frame(height: 1)
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("外观主题")
                .font(.system(size: 12.5, weight: .medium))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                themeOption(.system)
                themeOption(.light)
                themeOption(.fog)
                themeOption(.dark)
            }

            HStack {
                Text("正文字号")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                ForEach([13, 14, 15, 16], id: \.self) { size in
                    let selected = Int(settings.fontSize) == size
                    Button {
                        settings.fontSize = CGFloat(size)
                    } label: {
                        Text("\(size)")
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .frame(width: 34, height: 26)
                            .foregroundStyle(selected ? theme.onAccent : theme.ink)
                            .background(
                                selected ? theme.accent : theme.ink.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("正文字号 \(size) 点")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func themeOption(_ mode: AppearanceMode) -> some View {
        let sample = mode.theme(systemIsDark: colorScheme == .dark)
        let selected = settings.appearanceMode == mode
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            settings.appearanceMode = mode
        } label: {
            HStack(spacing: 7) {
                if mode == .system {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 15))
                        .foregroundStyle(sample.ink)
                        .frame(width: 18, height: 18)
                } else {
                    ZStack {
                        Circle()
                            .fill(sample.paper)
                            .overlay(Circle().strokeBorder(sample.ink.opacity(0.24), lineWidth: 1))
                        Circle()
                            .fill(sample.accent)
                            .frame(width: 9, height: 9)
                    }
                    .frame(width: 18, height: 18)
                }
                Text(mode.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(sample.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(sample.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(sample.paper, in: shape)
            .overlay {
                shape.strokeBorder(
                    selected ? sample.accent : sample.ink.opacity(0.18),
                    lineWidth: selected ? 1.5 : 1
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mode.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var journalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("启动时打开今日笔记", isOn: $settings.startInJournal)
                .font(.system(size: 12.5, weight: .medium))
                .toggleStyle(.switch)
                .controlSize(.small)
            Toggle("快速记录时识别日期、时间和标签", isOn: $settings.smartInput)
                .font(.system(size: 12.5, weight: .medium))
                .toggleStyle(.switch)
                .controlSize(.small)
            if settings.smartInput {
                Text("试试“明天买咖啡”“周五下午三点开会”“! 重要任务”或“#灵感 新想法”。回车才会保存，点“按原文”可取消本次识别。")
                    .font(.system(size: 11.5)).foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("选中文字可加入今天或指定日期。把任务手柄拖到日期上改期，拖出窗口可只看这一件。记录保存在“子弹笔记”子目录中。")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hotkeySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("全局呼出快捷键")
                .font(.system(size: 12.5, weight: .medium))

            HStack(spacing: 8) {
                Button {
                    if recorder.isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                } label: {
                    HStack {
                        Text(recorder.isRecording ? "请按下组合键…" : settings.hotkey.displayString)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                        Spacer()
                        Text(recorder.isRecording ? "Esc 取消" : "点击录制")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(recorder.isRecording ? theme.accent.opacity(0.14) : theme.ink.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(recorder.isRecording ? theme.accent : theme.line, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button("默认") {
                    stopRecording()
                    if onHotkeyChanged(.defaultCombo) {
                        settings.hotkey = .defaultCombo
                        uiState.showToast("已恢复默认快捷键 \(HotKeyCombo.defaultCombo.displayString)")
                    }
                }
                .buttonStyle(SoftSecondaryButtonStyle())
            }

            if let conflict = settings.hotkey.conflictDescription {
                Label("可能与 \(conflict) 冲突，建议换一个组合键", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.danger)
            } else {
                Text("按住 ⌘、⌥ 或 ⌃ 再按其他键，Esc 取消。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("保存位置")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                Button("选择文件夹…") {
                    pickFolder()
                }
                .buttonStyle(SoftSecondaryButtonStyle())
            }

            HStack(spacing: 7) {
                Image(systemName: "folder").foregroundStyle(theme.accent)
                Text(settings.displayStoragePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 12))
            .foregroundStyle(theme.secondary)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .help(settings.displayStoragePath)

            HStack(spacing: 6) {
                presetDirButton("lelede/便签", path: AppSettings.defaultObsidianLeledeDir)
                presetDirButton("lememo/便签", path: AppSettings.presetLememoDir)
                presetDirButton("独立本地", path: AppSettings.presetLocalDir)
            }
        }
    }

    private var launchAtLogin: some View {
        Toggle(isOn: Binding(
            get: { settings.launchAtLogin },
            set: { newVal in
                _ = LaunchAtLoginManager.setEnabled(newVal)
                settings.launchAtLogin = LaunchAtLoginManager.isEnabled
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("开机自动启动")
                    .font(.system(size: 12.5, weight: .medium))
                Text("静默常驻菜单栏，开机后即可直接按 \(settings.hotkey.displayString) 记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.muted)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("常用快捷键")
                .font(.system(size: 12.5, weight: .medium))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                shortcutRow("今日笔记 / 便签", "⌘T")
                shortcutRow("任务回顾", "⇧⌘M")
                shortcutRow("选区加入今天", "⇧⌘T")
                shortcutRow("撤销改期", "⌘Z")
                shortcutRow("新建便签", "⌘N")
                shortcutRow("搜索 / 切换", "⌘K")
                shortcutRow("固定悬浮窗", "⇧⌘P")
                shortcutRow("复制全文", "⇧⌘C")
                shortcutRow("粘贴截图", "⌘V")
                shortcutRow("隐藏浮窗", "Esc")
            }
        }
    }

    private func presetDirButton(_ title: String, path: String) -> some View {
        let isCurrent = settings.storageDirectoryPath == path
        return Button {
            if noteStore.switchStorageDirectory(to: path) {
                uiState.showToast("已切换目录至 \(title)")
            } else {
                uiState.showToast("切换失败：当前目录有未保存成功的便签或目标不可访问")
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? theme.onAccent : theme.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    isCurrent ? theme.accent : theme.ink.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func shortcutRow(_ label: String, _ keys: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.muted)
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private func pickFolder() {
        uiState.isShowingModalChild = true
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.canCreateDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = settings.storageDirectoryURL
        openPanel.prompt = "选择作为便签目录"
        let response = openPanel.runModal()
        uiState.isShowingModalChild = false
        if response == .OK, let url = openPanel.url {
            if noteStore.switchStorageDirectory(to: url.path) {
                uiState.showToast("已切换目录")
            } else {
                uiState.showToast("切换失败：当前目录有未保存成功的便签或目标不可访问")
            }
        }
    }

    private func startRecording() {
        stopRecording()
        recorder.isRecording = true
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbonMods: UInt32 = 0
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }

            // Require at least one non-shift modifier (Cmd / Opt / Ctrl) for a clean global hotkey
            let hasPrimaryMod = flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
            guard hasPrimaryMod else { return nil }

            let newCombo = HotKeyCombo(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            if onHotkeyChanged(newCombo) {
                settings.hotkey = newCombo
                uiState.showToast("全局快捷键已更新为 \(newCombo.displayString)")
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        recorder.isRecording = false
        if let m = recorderMonitor {
            NSEvent.removeMonitor(m)
            recorderMonitor = nil
        }
    }
}
