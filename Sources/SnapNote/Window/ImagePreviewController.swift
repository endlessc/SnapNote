import AppKit
import SwiftUI
import SnapNoteCore

@MainActor
final class ImagePreviewController: NSObject, NSWindowDelegate {
    static let shared = ImagePreviewController()

    private var panel: NSPanel?
    private var onClose: (() -> Void)?
    private var localMonitor: Any?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func applyAppearance(_ mode: AppearanceMode) {
        panel?.appearance = mode.panelAppearance
    }

    func show(url: URL, settings: AppSettings, onClose: @escaping () -> Void) {
        close()
        guard let image = NSImage(contentsOf: url) else {
            onClose()
            return
        }
        self.onClose = onClose

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let maxW = min(screenFrame.width * 0.72, 920)
        let maxH = min(screenFrame.height * 0.76, 720)
        let ratio = max(0.1, image.size.width / max(1, image.size.height))

        var imgW = min(maxW - 32, max(320, image.size.width))
        var imgH = imgW / ratio
        if imgH > maxH - 76 {
            imgH = maxH - 76
            imgW = imgH * ratio
        }

        let winW = max(380, imgW + 32)
        let winH = max(250, imgH + 72)
        let rect = NSRect(
            x: screenFrame.midX - winW / 2,
            y: screenFrame.midY - winH / 2,
            width: winW,
            height: winH
        )

        let p = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating + 1
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.delegate = self

        p.appearance = settings.appearanceMode.panelAppearance
        let view = ImagePreviewSheet(
            settings: settings,
            url: url,
            image: image,
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingView(rootView: view)
        host.wantsLayer = true
        host.layer?.cornerRadius = NoteTheme.cornerRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        p.contentView = host

        panel = p
        p.orderFrontRegardless()
        p.makeKey()

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Esc (53) or Space (49) closes Quick Look style preview
            if event.keyCode == 53 || event.keyCode == 49 {
                self?.close()
                return nil
            }
            return event
        }
    }

    func close() {
        if let m = localMonitor {
            NSEvent.removeMonitor(m)
            localMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        let cb = onClose
        onClose = nil
        cb?()
    }

    func windowWillClose(_ notification: Notification) {
        close()
    }
}

private struct ImagePreviewSheet: View {
    @ObservedObject var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    let url: URL
    let image: NSImage
    let onClose: () -> Void

    @State private var copied = false

    var body: some View {
        let theme = settings.appearanceMode.theme(systemIsDark: colorScheme == .dark)
        let shape = RoundedRectangle(cornerRadius: NoteTheme.cornerRadius, style: .continuous)

        ZStack {
            theme.paper

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.muted)
                    Text(url.lastPathComponent)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)

                    Button(copied ? "已复制" : "复制图片") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copied = false
                        }
                    }
                    .buttonStyle(SoftSecondaryButtonStyle())

                    Button("Finder 显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(SoftSecondaryButtonStyle())

                    Button {
                        onClose()
                    } label: {
                        Text("关闭")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("关闭预览 (Esc / Space)")
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(WindowDragArea())
                .overlay(alignment: .bottom) {
                    theme.line.frame(height: 0.6)
                }

                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(theme.ink)
        .tint(theme.accent)
        .environment(\.noteTheme, theme)
        .ignoresSafeArea()
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.line, lineWidth: 0.8).allowsHitTesting(false))
    }
}
