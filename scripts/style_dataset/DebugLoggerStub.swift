import Foundation

/// Minimal standalone DebugLogger stub used ONLY when compiling StyleDatasetCLI
/// alongside AudioBeatDetector.swift (never compiled into Vision.app).
public final class DebugLogger {
    public static let shared = DebugLogger()

    public enum Level: String {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
        case playback = "PLAY"
        case perf = "PERF"
    }

    public func log(_ message: String, level: Level = .info) {
        if level == .warning || level == .error {
            fputs("[\(level.rawValue)] \(message)\n", stderr)
        }
    }
}

/// Minimal stub for WaveformData referenced by AudioBeatDetector's classic marker helper.
public struct WaveformData {
    public let peaks: [Float]
    public let rms: [Float]
    public let binsPerSecond: Double
    public let durationSeconds: Double
    public init(peaks: [Float] = [], rms: [Float] = [], binsPerSecond: Double = 0, durationSeconds: Double = 0) {
        self.peaks = peaks
        self.rms = rms
        self.binsPerSecond = binsPerSecond
        self.durationSeconds = durationSeconds
    }
}
