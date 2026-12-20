import Foundation
import VoicePilotCore

public enum VoicePilotPaths {
    public static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("VoicePilot", isDirectory: true)
    }

    public static var voiceprintURL: URL {
        appSupport.appendingPathComponent("voiceprint.json")
    }
}

public enum EnrollmentCapture {
    public static func enroll(from samples: [[Float]], sampleRate: Double, verifier: SpeakerVerifier = AcousticSpeakerVerifier()) throws -> Voiceprint {
        try verifier.enroll(samples: samples, sampleRate: sampleRate)
    }
}