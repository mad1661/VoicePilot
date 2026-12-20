import AppKit
import AVFoundation
import ApplicationServices
import Speech

public struct PermissionItem: Identifiable {
    public var id: String { name }
    public var name: String
    public var granted: Bool
    public var settingsURL: URL
}

public enum PermissionsOnboarding {
    static var firstLaunch: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined &&
            SFSpeechRecognizer.authorizationStatus() == .notDetermined
    }

    public static func checklist() -> [PermissionItem] {
        [
            PermissionItem(
                name: "Microphone",
                granted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
            ),
            PermissionItem(
                name: "Speech Recognition",
                granted: SFSpeechRecognizer.authorizationStatus() == .authorized,
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")!
            ),
            PermissionItem(
                name: "Accessibility",
                granted: AXIsProcessTrusted(),
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            ),
            PermissionItem(
                name: "Screen Recording",
                granted: CGPreflightScreenCaptureAccess(),
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            ),
        ]
    }

    public static func requestMicrophone() async -> Bool {
        await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { ok in cont.resume(returning: ok) }
        }
    }

    public static func requestSpeech() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    public static func promptAccessibility() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}