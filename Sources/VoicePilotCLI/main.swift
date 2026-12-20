import Foundation
import VoicePilotCore

/// Linux/macOS CLI for router, policy, and release self-test without GUI.
let args = CommandLine.arguments.dropFirst()
guard let command = args.first else {
    print("Usage: voicepilot-cli route \"scroll down\" | selftest | logs [--lines N]")
    exit(1)
}

let router = FastPathRouter()
switch command {
case "route":
    let phrase = args.dropFirst().joined(separator: " ")
    if let m = router.match(transcript: phrase) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try! encoder.encode(m.action)
        print(String(decoding: data, as: UTF8.self))
    } else {
        print("{\"kind\":\"planner\"}")
    }
case "selftest":
    let report = VoicePilotSelfTest.run()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try! encoder.encode(report)
    print(String(decoding: data, as: UTF8.self))
    exit(report.failed == 0 ? 0 : 1)
case "logs":
    var lines = 200
    let rest = Array(args.dropFirst())
    if let i = rest.firstIndex(of: "--lines"), i + 1 < rest.count, let n = Int(rest[i + 1]) { lines = n }
    DebugLog.shared.flush()
    let url = DebugLog.shared.fileURL
    guard FileManager.default.fileExists(atPath: url.path) else {
        fputs("No debug log yet at \(url.path)\n", stderr)
        exit(1)
    }
    print(DebugLog.shared.tail(lines: lines))
default:
    fputs("Unknown command\n", stderr)
    exit(1)
}