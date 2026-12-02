import Foundation

/// One place for the app's name and fixed safety numbers (handout §7: "Keep the app name in one config constant").
public enum AppInfo {
    public static let name = "Penguins Tuning Assistant"
    public static let companionDSPName = "Penguin Tunes" // later phase only
    public static let version = "0.1.0"
    public static let repo = "penguins-tuning-assistant"
    public static let license = "GPLv3"
}

/// Hard safety limits. These are rules from the handout, not preferences.
public enum SafetyLimits {
    /// 70 dB C-weighted slow is the start level for everything.
    public static let baseSPL: Double = 70
    /// 85 dB SPL is the hard ceiling. The app never steps above it on its own.
    public static let hardCeilingSPL: Double = 85
    /// Absolute digital ceiling for any generated signal (dBFS). The limiter clamps here no matter what.
    public static let absoluteOutputCeilingDBFS: Double = -6
    /// Test tones used to confirm an output assignment.
    public static let testToneDBFS: Double = -30
    /// Starting output level for the very first SPL-walk step.
    public static let firstStepDBFS: Double = -40
    /// Measurement sample rates. 48 k minimum, 96 k preferred.
    public static let minimumSampleRate: Double = 48_000
    public static let preferredSampleRate: Double = 96_000
}
