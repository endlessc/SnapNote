import Foundation
import Carbon.HIToolbox
import SnapNoteCore

/// Registers a system-wide macOS global hotkey via Carbon RegisterEventHotKey.
/// Requires ZERO Accessibility or Input Monitoring permissions and works above fullscreen apps.
/// Atomically registers the new hotkey BEFORE unregistering the old one so failed swaps never leave the user without a shortcut.
@MainActor
final class GlobalHotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var activeHotKeyID: UInt32 = 0
    private var nextHotKeyID: UInt32 = 1
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    private static let hotKeySignature: OSType = 0x534E504E // 'SNPN'

    init() {
        installEventHandler()
    }

    deinit {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    @discardableResult
    func register(combo: HotKeyCombo, onTrigger: @escaping () -> Void) -> Bool {
        let candidateID = nextHotKeyID
        nextHotKeyID &+= 1
        if nextHotKeyID == 0 { nextHotKeyID = 1 }

        let eventHotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: candidateID)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            eventHotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )

        guard status == noErr, let newRef else {
            // Keep existing hotKeyRef & onTrigger intact on failure
            return false
        }

        // New shortcut succeeded -> now safely unregister the previous one
        if let oldRef = hotKeyRef {
            UnregisterEventHotKey(oldRef)
        }
        self.hotKeyRef = newRef
        self.activeHotKeyID = candidateID
        self.onTrigger = onTrigger
        return true
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
            activeHotKeyID = 0
        }
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let userData, let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr,
                      hotKeyID.signature == GlobalHotKeyManager.hotKeySignature else {
                    return noErr
                }
                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                let pressedID = hotKeyID.id
                Task { @MainActor in
                    guard manager.activeHotKeyID == pressedID else { return }
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }
}
