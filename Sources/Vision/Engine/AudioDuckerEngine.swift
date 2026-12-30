import Foundation
import AVFoundation
import CoreMedia
import CryptoKit

public struct AudioDuckingPoint: Codable, Sendable, Equatable {
    public let timeSec: Double
    public let gainDb: Double

    public init(timeSec: Double, gainDb: Double) {
        self.timeSec = timeSec
        self.gainDb = gainDb
    }
}

public struct AudioDuckingEnvelope: Codable, Sendable {
    public let ruleId: UUID
    public let fingerprint: String
    public let points: [AudioDuckingPoint]
    public let speechIntervalCount: Int
    public let totalDurationSec: Double

    public init(
        ruleId: UUID,
        fingerprint: String,
        points: [AudioDuckingPoint],
        speechIntervalCount: Int,
        totalDurationSec: Double
    ) {
        self.ruleId = ruleId
        self.fingerprint = fingerprint
        self.points = points
        self.speechIntervalCount = speechIntervalCount
        self.totalDurationSec = totalDurationSec
    }

    public func gainDb(at timeSec: Double) -> Double {
        guard !points.isEmpty else { return 0.0 }
        if timeSec <= points[0].timeSec { return points[0].gainDb }
        let lastIdx = points.count - 1
        if timeSec >= points[lastIdx].timeSec { return points[lastIdx].gainDb }

        var lo = 0
        var hi = lastIdx
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if points[mid].timeSec <= timeSec {
                lo = mid
            } else {
                hi = mid
            }
        }
        let p0 = points[lo]
        let p1 = points[hi]
        let dt = p1.timeSec - p0.timeSec
        guard dt > 1e-6 else { return p1.gainDb }
        let u = (timeSec - p0.timeSec) / dt
        return p0.gainDb + (p1.gainDb - p0.gainDb) * u
    }

    public func linearGain(at timeSec: Double) -> Float {
        let db = gainDb(at: timeSec)
        if db <= -59.5 { return 0.0 }
        return Float(pow(10.0, db / 20.0))
    }
}

public enum AudioDuckerState: Equatable, Sendable {
    case idle
    case waitingForVoiceIsolation(missingCount: Int)
    case computing(progress: Double)
    case ready(speechCount: Int)
    case failed(String)
}

/// Organic, look-ahead, post-Voice-Isolation Auto-Ducker engine.
/// Computes smooth piecewise-linear dB gain envelopes across grouped target music tracks
/// driven by the *effective output* energy of source speech tracks (using cached VI stems whenever active).
public final class AudioDuckerEngine: @unchecked Sendable {
    public static let shared = AudioDuckerEngine()
    public static let stateChangedNotification = Notification.Name("AudioDuckerEngine.stateChanged")

    public static let hopSeconds: Double = 0.02 // 50 Hz envelope resolution

    private let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Vision/AudioDucker", isDirectory: true)
    }()

    private let lock = NSLock()
    private var memoryByFingerprint: [String: AudioDuckingEnvelope] = [:]
    private var latestByRule: [String: AudioDuckingEnvelope] = [:] // "\(timelineId.uuidString)|\(ruleId.uuidString)"
    private var statesByRule: [UUID: AudioDuckerState] = [:]

    private init() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Public Inspection & State

    public func state(for ruleId: UUID) -> AudioDuckerState {
        lock.lock()
        defer { lock.unlock() }
        return statesByRule[ruleId] ?? .idle
    }

    private func setState(_ newState: AudioDuckerState, for ruleId: UUID) {
        lock.lock()
        statesByRule[ruleId] = newState
        lock.unlock()
        postStateChanged(ruleId: ruleId)
    }

    public func computeFingerprint(for rule: AudioDuckingRule, in timeline: TimelineModel) -> String {
        var parts: [String] = [
            "v1",
            String(format: "%.2f", rule.clampedDuckAmountDb),
            String(format: "%.2f", rule.clampedSensitivityDb),
            String(format: "%.2f", rule.clampedShortPauseHoldSeconds),
            String(format: "%.2f", rule.clampedLongPauseFullLiftSeconds),
            String(format: "%.3f", rule.clampedPartialLiftPercent),
            rule.sourceTrackIds.map(String.init).joined(separator: ",")
        ]

        let fm = FileManager.default
        for srcId in rule.sourceTrackIds {
            guard let track = timeline.audioTracks.first(where: { $0.id == srcId }), track.isEnabled else {
                parts.append("T\(srcId):off")
                continue
            }
            parts.append(String(format: "T%d:vol=%.2f,vi=%d/%@/%.2f", srcId, track.volumeDb, track.voiceIsolation.isEnabled ? 1 : 0, track.voiceIsolation.engine.rawValue, track.voiceIsolation.clampedIntensity))
            for clip in track.clips where clip.isEnabled && !clip.isOrphan {
                let rawURL = clip.mediaItem.url
                let path = rawURL.path
                var fileSig = "missing"
                if let attrs = try? fm.attributesOfItem(atPath: path) {
                    let sz = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    let mtime = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0))
                    fileSig = "\(sz)@\(mtime)"
                }
                let effVI = timeline.effectiveVoiceIsolation(for: clip, on: track)
                let stemSig: String
                if effVI.isActive {
                    if let stem = VoiceIsolationEngine.shared.cachedStem(for: clip, effectiveVI: effVI) {
                        stemSig = stem.fileURL.lastPathComponent
                    } else {
                        stemSig = "pending"
                    }
                } else {
                    stemSig = "dry"
                }
                parts.append(String(
                    format: "C:%@|%@|%@|%.3f|%.3f|%.3f|%.3f|%.3f|%.2f|%.2f|%.2f|%@|%.2f|%@",
                    clip.id.uuidString,
                    path,
                    fileSig,
                    CMTimeGetSeconds(clip.timelineStart),
                    CMTimeGetSeconds(clip.duration),
                    CMTimeGetSeconds(clip.sourceIn),
                    CMTimeGetSeconds(clip.sourceOut),
                    clip.speed,
                    clip.volumeDb,
                    clip.fadeInSeconds,
                    clip.fadeOutSeconds,
                    effVI.isActive ? effVI.engine.rawValue : "off",
                    effVI.clampedIntensity,
                    stemSig
                ))
            }
        }
        parts.append(String(format: "dur=%.2f", CMTimeGetSeconds(timeline.totalDuration)))
        let digest = SHA256.hash(data: Data(parts.joined(separator: ";").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public func cachedEnvelope(for timeline: TimelineModel, targetTrackId: Int) -> AudioDuckingEnvelope? {
        guard let rule = timeline.activeDuckingRule(forTargetTrackId: targetTrackId) else {
            return nil
        }
        return cachedEnvelope(for: rule, in: timeline)
    }

    public func cachedEnvelope(for rule: AudioDuckingRule, in timeline: TimelineModel) -> AudioDuckingEnvelope? {
        guard rule.isEnabled && !rule.sourceTrackIds.isEmpty else { return nil }
        let fp = computeFingerprint(for: rule, in: timeline)
        lock.lock()
        if let mem = memoryByFingerprint[fp] {
            lock.unlock()
            return mem
        }
        lock.unlock()

        let fileURL = cacheDirectory.appendingPathComponent("duck_\(fp).json")
        if FileManager.default.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(AudioDuckingEnvelope.self, from: data) {
            lock.lock()
            memoryByFingerprint[fp] = decoded
            latestByRule["\(timeline.id.uuidString)|\(rule.id.uuidString)"] = decoded
            statesByRule[rule.id] = .ready(speechCount: decoded.speechIntervalCount)
            lock.unlock()
            return decoded
        }
        return nil
    }

    public func missingRules(in timeline: TimelineModel) -> [AudioDuckingRule] {
        timeline.audioDuckingRules.filter { rule in
            rule.isEnabled && !rule.targetTrackIds.isEmpty && !rule.sourceTrackIds.isEmpty && cachedEnvelope(for: rule, in: timeline) == nil
        }
    }

    // MARK: - Envelope Computation (Post-VI RMS + Hysteresis VAD + Organic Pause-Aware Curves)

    @discardableResult
    public func computeEnvelope(
        for rule: AudioDuckingRule,
        in timeline: TimelineModel,
        forceRecompute: Bool = false,
        progressHandler: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AudioDuckingEnvelope {
        let fp = computeFingerprint(for: rule, in: timeline)
        if !forceRecompute, let existing = cachedEnvelope(for: rule, in: timeline), existing.fingerprint == fp {
            return existing
        }

        setState(.computing(progress: 0.0), for: rule.id)
        progressHandler?(0.0)

        let totalSec = max(0.1, CMTimeGetSeconds(timeline.totalDuration))
        let hop = Self.hopSeconds
        let numFrames = max(2, Int(ceil(totalSec / hop)) + 1)
        var energySq = [Double](repeating: 0.0, count: numFrames)

        // Snapshot source clip descriptors on current thread before async reading
        struct SourceJob {
            let clipURL: URL
            let isStem: Bool
            let rangeStartSec: Double
            let rangeDurSec: Double
            let timelineStartSec: Double
            let timelineDurSec: Double
            let speed: Double
            let gain: Double
            let fadeInSec: Double
            let fadeOutSec: Double
        }

        var jobs: [SourceJob] = []
        for srcId in rule.sourceTrackIds {
            guard let track = timeline.audioTracks.first(where: { $0.id == srcId }), track.isEnabled else { continue }
            let trackGain = Double(track.linearGain)
            guard trackGain > 1e-4 else { continue }

            for clip in track.clips where clip.isEnabled && !clip.isOrphan {
                let clipGain = Double(clip.linearGain) * trackGain
                guard clipGain > 1e-4 else { continue }
                let tlStart = max(0.0, CMTimeGetSeconds(clip.timelineStart))
                let tlDur = max(0.01, CMTimeGetSeconds(clip.duration))
                let speed = clip.speed > 0.0 ? clip.speed : 1.0
                let srcIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
                let srcDur = max(0.01, CMTimeGetSeconds(clip.sourceDuration))
                let effVI = timeline.effectiveVoiceIsolation(for: clip, on: track)

                if effVI.isActive {
                    let mix = effVI.clampedIntensity
                    if let stem = VoiceIsolationEngine.shared.cachedStem(for: clip, effectiveVI: effVI),
                       FileManager.default.fileExists(atPath: stem.fileURL.path) {
                        let stemOffset = max(0.0, srcIn - stem.rangeStartSeconds)
                        let wetGain = (mix >= 0.995) ? clipGain : (clipGain * mix)
                        jobs.append(SourceJob(
                            clipURL: stem.fileURL,
                            isStem: true,
                            rangeStartSec: stemOffset,
                            rangeDurSec: srcDur,
                            timelineStartSec: tlStart,
                            timelineDurSec: tlDur,
                            speed: speed,
                            gain: wetGain,
                            fadeInSec: clip.fadeInSeconds,
                            fadeOutSec: clip.fadeOutSeconds
                        ))
                        if mix < 0.995 {
                            let dryURL = VoiceIsolationEngine.shared.sourceAudioURL(for: clip)
                            if FileManager.default.fileExists(atPath: dryURL.path) {
                                jobs.append(SourceJob(
                                    clipURL: dryURL,
                                    isStem: false,
                                    rangeStartSec: srcIn,
                                    rangeDurSec: srcDur,
                                    timelineStartSec: tlStart,
                                    timelineDurSec: tlDur,
                                    speed: speed,
                                    gain: clipGain * (1.0 - mix),
                                    fadeInSec: clip.fadeInSeconds,
                                    fadeOutSec: clip.fadeOutSeconds
                                ))
                            }
                        }
                        continue
                    }
                }

                let rawURL = VoiceIsolationEngine.shared.sourceAudioURL(for: clip)
                if FileManager.default.fileExists(atPath: rawURL.path) {
                    jobs.append(SourceJob(
                        clipURL: rawURL,
                        isStem: false,
                        rangeStartSec: srcIn,
                        rangeDurSec: srcDur,
                        timelineStartSec: tlStart,
                        timelineDurSec: tlDur,
                        speed: speed,
                        gain: clipGain,
                        fadeInSec: clip.fadeInSeconds,
                        fadeOutSec: clip.fadeOutSeconds
                    ))
                }
            }
        }

        let totalJobs = max(1, jobs.count)
        for (idx, job) in jobs.enumerated() {
            if Task.isCancelled {
                setState(.idle, for: rule.id)
                throw CancellationError()
            }
            do {
                try await Self.accumulateRMS(
                    from: job.clipURL,
                    sourceStartSec: job.rangeStartSec,
                    sourceDurSec: job.rangeDurSec,
                    timelineStartSec: job.timelineStartSec,
                    timelineDurSec: job.timelineDurSec,
                    speed: job.speed,
                    gain: job.gain,
                    fadeInSec: job.fadeInSec,
                    fadeOutSec: job.fadeOutSec,
                    hopSec: hop,
                    into: &energySq
                )
            } catch {
                DebugLogger.shared.log("Auto-Ducker: errore lettura '\(job.clipURL.lastPathComponent)': \(error.localizedDescription)", level: .warning)
            }
            let p = Double(idx + 1) / Double(totalJobs) * 0.85
            setState(.computing(progress: p), for: rule.id)
            progressHandler?(p)
        }

        var rms = [Double](repeating: 0.0, count: numFrames)
        for i in 0..<numFrames {
            rms[i] = sqrt(max(0.0, energySq[i]))
        }

        let result = Self.buildOrganicEnvelope(
            rms: rms,
            hopSec: hop,
            totalDurationSec: totalSec,
            rule: rule,
            fingerprint: fp
        )

        lock.lock()
        memoryByFingerprint[fp] = result
        latestByRule["\(timeline.id.uuidString)|\(rule.id.uuidString)"] = result
        statesByRule[rule.id] = .ready(speechCount: result.speechIntervalCount)
        lock.unlock()

        if let data = try? JSONEncoder().encode(result) {
            let fileURL = cacheDirectory.appendingPathComponent("duck_\(fp).json")
            try? data.write(to: fileURL, options: .atomic)
        }

        progressHandler?(1.0)
        postStateChanged(ruleId: rule.id)
        DebugLogger.shared.log(
            "Auto-Ducker pronto: \(result.speechIntervalCount) segmenti parlato, \(result.points.count) keyframe (target: \(rule.targetTrackIds.map { "A\($0 + 1)" }.joined(separator: ",")))",
            level: .info
        )
        return result
    }

    // MARK: - Pure Envelope Builder (unit-testable)

    public static func buildOrganicEnvelope(
        rms rawRMS: [Double],
        hopSec: Double,
        totalDurationSec: Double,
        rule: AudioDuckingRule,
        fingerprint: String = "test"
    ) -> AudioDuckingEnvelope {
        let numFrames = rawRMS.count
        guard numFrames >= 2 else {
            return AudioDuckingEnvelope(
                ruleId: rule.id,
                fingerprint: fingerprint,
                points: [AudioDuckingPoint(timeSec: 0, gainDb: 0), AudioDuckingPoint(timeSec: max(0.1, totalDurationSec), gainDb: 0)],
                speechIntervalCount: 0,
                totalDurationSec: totalDurationSec
            )
        }

        // 1) Mild 3-frame (60ms) smoothing
        var rms = [Double](repeating: 0.0, count: numFrames)
        for i in 0..<numFrames {
            let lo = max(0, i - 1)
            let hi = min(numFrames - 1, i + 1)
            var sum = 0.0
            for k in lo...hi { sum += rawRMS[k] }
            rms[i] = sum / Double(hi - lo + 1)
        }

        // 2) Dual-threshold hysteresis VAD
        let onThresh = pow(10.0, rule.clampedSensitivityDb / 20.0)
        let offThresh = pow(10.0, (rule.clampedSensitivityDb - 6.0) / 20.0)
        let minOnFrames = 6   // 120ms consecutive above onset threshold
        let minOffFrames = 18 // 360ms consecutive below release threshold

        var rawIntervals: [(start: Double, end: Double)] = []
        var inSpeech = false
        var speechStartIdx = 0
        var aboveCount = 0
        var belowCount = 0

        for i in 0..<numFrames {
            let v = rms[i]
            if !inSpeech {
                if v >= onThresh {
                    aboveCount += 1
                    if aboveCount >= minOnFrames {
                        inSpeech = true
                        speechStartIdx = max(0, i - minOnFrames + 1)
                        belowCount = 0
                    }
                } else {
                    aboveCount = 0
                }
            } else {
                if v < offThresh {
                    belowCount += 1
                    if belowCount >= minOffFrames {
                        let endIdx = max(speechStartIdx, i - minOffFrames + 1)
                        rawIntervals.append((Double(speechStartIdx) * hopSec, Double(endIdx) * hopSec))
                        inSpeech = false
                        aboveCount = 0
                        belowCount = 0
                    }
                } else {
                    belowCount = 0
                }
            }
        }
        if inSpeech {
            rawIntervals.append((Double(speechStartIdx) * hopSec, min(totalDurationSec, Double(numFrames - 1) * hopSec)))
        }

        // 3) Merge speech segments separated by < 0.50s
        var speech: [(start: Double, end: Double)] = []
        for seg in rawIntervals {
            if let last = speech.last, seg.start - last.end < 0.50 {
                speech[speech.count - 1].end = max(last.end, seg.end)
            } else {
                speech.append(seg)
            }
        }

        guard !speech.isEmpty else {
            return AudioDuckingEnvelope(
                ruleId: rule.id,
                fingerprint: fingerprint,
                points: [AudioDuckingPoint(timeSec: 0, gainDb: 0), AudioDuckingPoint(timeSec: totalDurationSec, gainDb: 0)],
                speechIntervalCount: 0,
                totalDurationSec: totalDurationSec
            )
        }

        // 4) Two-stage organic pause-aware look-ahead envelope
        let duckDb = rule.clampedDuckAmountDb // negative, e.g. -14.0
        let shortHold = rule.clampedShortPauseHoldSeconds
        let longLift = rule.clampedLongPauseFullLiftSeconds
        let partialLift = rule.clampedPartialLiftPercent
        let preDuckLead = 0.55
        let preDuckSettle = 0.10
        let postSpeechHold = 1.00

        @inline(__always)
        func smoothstep(_ t: Double) -> Double {
            let x = max(0.0, min(1.0, t))
            return 0.5 - 0.5 * cos(.pi * x)
        }

        var targetDb = [Double](repeating: 0.0, count: numFrames)

        func setRangeDb(_ t0: Double, _ t1: Double, valueFn: (Double) -> Double) {
            let i0 = max(0, Int(floor(t0 / hopSec)))
            let i1 = min(numFrames - 1, Int(ceil(t1 / hopSec)))
            guard i1 >= i0 else { return }
            for i in i0...i1 {
                let t = Double(i) * hopSec
                if t >= t0 && t <= t1 {
                    targetDb[i] = valueFn(t)
                }
            }
        }

        // Lead-in before first speech segment
        let s0 = speech[0].start
        let leadStart = max(0.0, s0 - preDuckLead)
        let leadEnd = min(totalDurationSec, s0 + preDuckSettle)
        setRangeDb(leadStart, leadEnd) { t in
            let span = max(0.05, leadEnd - leadStart)
            return duckDb * smoothstep((t - leadStart) / span)
        }

        // Speech segments + inter-speech pauses
        for idx in 0..<speech.count {
            let seg = speech[idx]
            setRangeDb(seg.start, seg.end) { _ in duckDb }

            guard idx + 1 < speech.count else { continue }
            let nextSeg = speech[idx + 1]
            let gapStart = seg.end
            let gapEnd = nextSeg.start
            let gapDur = gapEnd - gapStart

            if gapDur <= 0.0 { continue }

            // Compute target peak lift fraction for this pause duration
            let liftFrac: Double
            if gapDur < 3.0 {
                liftFrac = 0.0
            } else if gapDur < shortHold {
                let u = (gapDur - 3.0) / max(0.5, shortHold - 3.0)
                liftFrac = partialLift * 0.40 * u
            } else if gapDur < longLift {
                let u = (gapDur - shortHold) / max(0.5, longLift - shortHold)
                liftFrac = partialLift + (1.0 - partialLift) * (u * u)
            } else {
                liftFrac = 1.0
            }

            if liftFrac <= 0.01 {
                setRangeDb(gapStart, gapEnd) { _ in duckDb }
                continue
            }

            let peakDb = duckDb * (1.0 - liftFrac) // closer to 0 dB as liftFrac -> 1.0
            let holdAfter = min(postSpeechHold, gapDur * 0.18)
            let dipBeforeEnd = gapEnd + preDuckSettle
            let dipLead = min(preDuckLead + 0.35, gapDur * 0.30)
            let riseStart = gapStart + holdAfter
            let dipStart = max(riseStart, gapEnd - dipLead)
            let avail = max(0.1, dipStart - riseStart)
            let riseDur = min(2.4, avail * 0.48)
            let riseEnd = riseStart + riseDur

            setRangeDb(gapStart, riseStart) { _ in duckDb }
            setRangeDb(riseStart, riseEnd) { t in
                let u = smoothstep((t - riseStart) / max(0.05, riseDur))
                return duckDb + (peakDb - duckDb) * u
            }
            if dipStart > riseEnd {
                setRangeDb(riseEnd, dipStart) { _ in peakDb }
            }
            setRangeDb(dipStart, min(totalDurationSec, dipBeforeEnd)) { t in
                let span = max(0.05, dipBeforeEnd - dipStart)
                let u = smoothstep((t - dipStart) / span)
                return peakDb + (duckDb - peakDb) * u
            }
        }

        // Tail release after last speech segment
        let eLast = speech[speech.count - 1].end
        let tailHoldEnd = min(totalDurationSec, eLast + 1.2)
        let tailRiseEnd = min(totalDurationSec, tailHoldEnd + 2.5)
        setRangeDb(eLast, tailHoldEnd) { _ in duckDb }
        if tailRiseEnd > tailHoldEnd {
            setRangeDb(tailHoldEnd, tailRiseEnd) { t in
                let u = smoothstep((t - tailHoldEnd) / max(0.05, tailRiseEnd - tailHoldEnd))
                return duckDb * (1.0 - u)
            }
        }

        // Ensure timeline ends cleanly
        let densePoints: [AudioDuckingPoint] = (0..<numFrames).map { i in
            AudioDuckingPoint(timeSec: min(totalDurationSec, Double(i) * hopSec), gainDb: targetDb[i])
        }
        let simplified = simplifyRDP(densePoints, epsilonDb: 0.15)
        return AudioDuckingEnvelope(
            ruleId: rule.id,
            fingerprint: fingerprint,
            points: simplified,
            speechIntervalCount: speech.count,
            totalDurationSec: totalDurationSec
        )
    }

    private static func simplifyRDP(_ pts: [AudioDuckingPoint], epsilonDb: Double) -> [AudioDuckingPoint] {
        guard pts.count > 2 else { return pts }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true
        keep[pts.count - 1] = true

        var stack: [(Int, Int)] = [(0, pts.count - 1)]
        while let (lo, hi) = stack.popLast() {
            if hi - lo <= 1 { continue }
            let p0 = pts[lo]
            let p1 = pts[hi]
            let dt = p1.timeSec - p0.timeSec
            var maxErr = -1.0
            var maxIdx = lo
            for i in (lo + 1)..<hi {
                let p = pts[i]
                let interpDb: Double
                if dt > 1e-6 {
                    let u = (p.timeSec - p0.timeSec) / dt
                    interpDb = p0.gainDb + (p1.gainDb - p0.gainDb) * u
                } else {
                    interpDb = p0.gainDb
                }
                let err = abs(p.gainDb - interpDb)
                if err > maxErr {
                    maxErr = err
                    maxIdx = i
                }
            }
            if maxErr > epsilonDb {
                keep[maxIdx] = true
                stack.append((lo, maxIdx))
                stack.append((maxIdx, hi))
            }
        }

        var out: [AudioDuckingPoint] = []
        out.reserveCapacity(pts.count / 4)
        for i in 0..<pts.count where keep[i] {
            out.append(pts[i])
        }
        return out
    }

    // MARK: - AVAssetReader RMS Scanner

    private static func accumulateRMS(
        from url: URL,
        sourceStartSec: Double,
        sourceDurSec: Double,
        timelineStartSec: Double,
        timelineDurSec: Double,
        speed: Double,
        gain: Double,
        fadeInSec: Double,
        fadeOutSec: Double,
        hopSec: Double,
        into energySq: inout [Double]
    ) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { return }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0.0, sourceStartSec), preferredTimescale: 48000),
            duration: CMTime(seconds: max(0.01, sourceDurSec), preferredTimescale: 48000)
        )
        let sampleRate = 48_000.0
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let mixOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: outputSettings)
        mixOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(mixOutput) else { return }
        reader.add(mixOutput)
        guard reader.startReading() else { return }

        let samplesPerHop = max(1, Int((hopSec * sampleRate * speed).rounded()))
        var accumSumSq = 0.0
        var accumCount = 0
        var hopIdx = 0
        let maxFrames = energySq.count

        func flushHop() {
            guard accumCount > 0 else { return }
            let localTLSec = Double(hopIdx) * hopSec
            let absTLSec = timelineStartSec + localTLSec
            let outIdx = Int((absTLSec / hopSec).rounded())
            if outIdx >= 0 && outIdx < maxFrames && localTLSec <= timelineDurSec + hopSec {
                var fade = 1.0
                if fadeInSec > 0.005 && localTLSec < fadeInSec {
                    fade = min(fade, max(0.0, localTLSec / fadeInSec))
                }
                let rem = timelineDurSec - localTLSec
                if fadeOutSec > 0.005 && rem < fadeOutSec {
                    fade = min(fade, max(0.0, rem / fadeOutSec))
                }
                let meanSq = accumSumSq / Double(accumCount)
                let scaledGain = gain * fade
                energySq[outIdx] += meanSq * scaledGain * scaledGain
            }
            accumSumSq = 0.0
            accumCount = 0
            hopIdx += 1
        }

        while let sb = mixOutput.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let blockBuf = CMSampleBufferGetDataBuffer(sb) else { continue }
            var lengthAtOffset = 0
            var totalLength = 0
            var dataPtr: UnsafeMutablePointer<CChar>?
            let status = CMBlockBufferGetDataPointer(
                blockBuf,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPtr
            )
            guard status == kCMBlockBufferNoErr, let ptr = dataPtr, totalLength >= 4 else { continue }
            let floatCount = totalLength / MemoryLayout<Float>.size
            ptr.withMemoryRebound(to: Float.self, capacity: floatCount) { fPtr in
                for i in 0..<floatCount {
                    let s = Double(fPtr[i])
                    accumSumSq += s * s
                    accumCount += 1
                    if accumCount >= samplesPerHop {
                        flushHop()
                    }
                }
            }
        }
        flushHop()
    }

    // MARK: - Export Pre-Warm & Cache Maintenance

    public func prepareCacheForExport(
        timeline: TimelineModel,
        progressHandler: (@Sendable (Double, String) -> Void)? = nil
    ) async throws {
        let missing = missingRules(in: timeline)
        guard !missing.isEmpty else { return }
        let total = Double(missing.count)
        for (idx, rule) in missing.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            progressHandler?(Double(idx) / total, "Auto-Ducker (\(idx + 1)/\(missing.count))...")
            _ = try await computeEnvelope(for: rule, in: timeline) { p in
                progressHandler?((Double(idx) + p) / total, "Auto-Ducker (\(idx + 1)/\(missing.count))...")
            }
        }
    }

    public func diskCacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for u in urls where u.pathExtension.lowercased() == "json" {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    public func clearCache() {
        lock.lock()
        memoryByFingerprint.removeAll()
        latestByRule.removeAll()
        statesByRule.removeAll()
        lock.unlock()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                try? fm.removeItem(at: f)
            }
        }
        postStateChanged(ruleId: nil)
    }

    private func postStateChanged(ruleId: UUID?) {
        let post = {
            NotificationCenter.default.post(
                name: Self.stateChangedNotification,
                object: nil,
                userInfo: ruleId.map { ["ruleId": $0] }
            )
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}
