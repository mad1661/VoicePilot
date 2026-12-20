import AppKit
import Carbon
import Foundation
import VoicePilotCore

@MainActor
public final class GlobalHotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var onSummon: (() -> Void)?

    public init() {}

    /// Summon hotkey: Option + Space (moved off Control + Space, which Skydive owns).
    public func registerOptionSpace(onSummon: @escaping () -> Void) {
        self.onSummon = onSummon
        unregister()

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData else { return noErr }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if hotKeyID.id == 1 {
                    Task { @MainActor in manager.onSummon?() }
                }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        guard status == noErr else {
            DebugLog.shared.log("hotkey", "Option+Space: failed to install hotkey handler (status \(status))")
            return
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x5650_4C54), id: 1) // VPLT
        let registerStatus = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        if registerStatus == noErr {
            DebugLog.shared.log("hotkey", "registered summon hotkey Option+Space (⌥Space)")
        } else {
            DebugLog.shared.log("hotkey", "failed to register summon hotkey Option+Space (status \(registerStatus))")
        }
    }

    public func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }
}