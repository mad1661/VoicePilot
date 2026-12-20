import Foundation

/// Magic `CGEvent` source user-data tag for VoicePilot synthetic input (ignored by takeover monitors).
public enum SyntheticInputTag {
    public static let userData: Int64 = 0x0050_5049_4C_4F54 // "VPILOT"
}