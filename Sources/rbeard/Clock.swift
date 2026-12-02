import Foundation

/// Interval clocks immune to wall-clock changes (NTP, manual edits).
enum Clock {
    /// Seconds of awake time; stops while the Mac sleeps.
    static func awake() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
    /// Seconds including sleep.
    static func total() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
}
