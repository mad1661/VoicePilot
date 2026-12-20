import Foundation

/// Detects an emergency Double-Escape press (two Esc presses within the threshold window).
public struct DoubleEscapeDetector: Sendable {
    public let windowSeconds: TimeInterval
    private var lastEscapeTime: TimeInterval?

    public init(windowSeconds: TimeInterval = 0.45) {
        self.windowSeconds = windowSeconds
    }

    /// Records a key press. Returns true when this press completes a Double-Esc emergency stop.
    public mutating func recordKeyDown(keyCode: UInt16, at timestamp: TimeInterval) -> Bool {
        guard keyCode == 53 else {
            lastEscapeTime = nil
            return false
        }
        if let prev = lastEscapeTime, timestamp - prev <= windowSeconds, timestamp >= prev {
            lastEscapeTime = nil
            return true
        }
        lastEscapeTime = timestamp
        return false
    }

    public mutating func reset() {
        lastEscapeTime = nil
    }
}
