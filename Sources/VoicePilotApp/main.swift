import AppKit
import VoicePilotMac

@main
struct VoicePilotMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = VoicePilotAppDelegate()
        app.delegate = delegate
        app.run()
    }
}