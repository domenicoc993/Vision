import Foundation

public enum StyleProfile: String, CaseIterable, Codable, Sendable {
    case reelSocial = "reel_social"
    case spotRecap = "spot_recap"
    case trailerEventi = "trailer_eventi"
    case filmEventi = "film_eventi"

    public var displayName: String {
        switch self {
        case .reelSocial: return "Reel Social"
        case .spotRecap: return "Spot & Recap"
        case .trailerEventi: return "Trailer Eventi"
        case .filmEventi: return "Film Eventi"
        }
    }

    public var modelFileName: String {
        "StyleCutter_\(rawValue)"
    }
}

public struct StyleEnergyTierPrior: Codable, Sendable, Hashable {
    public let medianBeats: Double
    public let p15Beats: Double
    public let p85Beats: Double
    public let logDurMean: Double
    public let logDurStd: Double
    public let targetCutsPerMinute: Double

    public init(
        medianBeats: Double,
        p15Beats: Double,
        p85Beats: Double,
        logDurMean: Double,
        logDurStd: Double,
        targetCutsPerMinute: Double
    ) {
        self.medianBeats = medianBeats
        self.p15Beats = p15Beats
        self.p85Beats = p85Beats
        self.logDurMean = logDurMean
        self.logDurStd = logDurStd
        self.targetCutsPerMinute = targetCutsPerMinute
    }
}

public struct StylePacingPrior: Codable, Sendable, Hashable {
    public let profile: String
    public let videoCount: Int
    public let totalCuts: Int
    public let totalSlots: Int
    public let baseCutRate: Double
    public let minGapSeconds: Double
    public let maxGapSeconds: Double
    public let minGapBeats: Double
    public let maxGapBeats: Double
    public let quietTier: StyleEnergyTierPrior
    public let midTier: StyleEnergyTierPrior
    public let highTier: StyleEnergyTierPrior
    public let downbeatCutRate: Double
    public let beatCutRate: Double
    public let subbeatCutRate: Double
    public let burstContinueRate: Double
    public let maxBurstStreak: Int
    public let medianSignedOffsetMs: Double
    public let valRocAuc: Double
    public let valF1: Double
    public let valPrecision: Double
    public let valRecall: Double
    public let valCutRateErrorPct: Double

    public init(
        profile: String,
        videoCount: Int,
        totalCuts: Int,
        totalSlots: Int,
        baseCutRate: Double,
        minGapSeconds: Double,
        maxGapSeconds: Double,
        minGapBeats: Double,
        maxGapBeats: Double,
        quietTier: StyleEnergyTierPrior,
        midTier: StyleEnergyTierPrior,
        highTier: StyleEnergyTierPrior,
        downbeatCutRate: Double,
        beatCutRate: Double,
        subbeatCutRate: Double,
        burstContinueRate: Double,
        maxBurstStreak: Int,
        medianSignedOffsetMs: Double,
        valRocAuc: Double,
        valF1: Double,
        valPrecision: Double,
        valRecall: Double,
        valCutRateErrorPct: Double
    ) {
        self.profile = profile
        self.videoCount = videoCount
        self.totalCuts = totalCuts
        self.totalSlots = totalSlots
        self.baseCutRate = baseCutRate
        self.minGapSeconds = minGapSeconds
        self.maxGapSeconds = maxGapSeconds
        self.minGapBeats = minGapBeats
        self.maxGapBeats = maxGapBeats
        self.quietTier = quietTier
        self.midTier = midTier
        self.highTier = highTier
        self.downbeatCutRate = downbeatCutRate
        self.beatCutRate = beatCutRate
        self.subbeatCutRate = subbeatCutRate
        self.burstContinueRate = burstContinueRate
        self.maxBurstStreak = maxBurstStreak
        self.medianSignedOffsetMs = medianSignedOffsetMs
        self.valRocAuc = valRocAuc
        self.valF1 = valF1
        self.valPrecision = valPrecision
        self.valRecall = valRecall
        self.valCutRateErrorPct = valCutRateErrorPct
    }
}

public struct StyleCutterPriorsBundle: Codable, Sendable {
    public let version: Int
    public let trainedAt: String
    public let profiles: [String: StylePacingPrior]

    public init(version: Int, trainedAt: String, profiles: [String: StylePacingPrior]) {
        self.version = version
        self.trainedAt = trainedAt
        self.profiles = profiles
    }
}

/// Exact 31-feature vector shared verbatim between CreateML training and Vision CoreML runtime.
public struct StyleSlotFeatureVector: Sendable {
    public static let featureNames: [String] = [
        "isBeat",
        "isDownbeat",
        "beatInBar0",
        "beatInBar1",
        "beatInBar2",
        "beatInBar3",
        "isPhrase4Start",
        "isPhrase8Start",
        "globalStrength",
        "envJump",
        "localRatio",
        "localRmsNorm",
        "beatProb",
        "downbeatProb",
        "lowEnergy",
        "midEnergy",
        "highEnergy",
        "lowFlux",
        "midFlux",
        "highFlux",
        "spectralNovelty",
        "rmsLift",
        "relativePosition",
        "bpmNorm",
        "prevStrength",
        "nextStrength",
        "strengthLocalDiff",
        "isLocalStrengthPeak",
        "envJumpLocalDiff",
        "lowFluxLocalDiff",
        "localEnergyMean4s"
    ]

    public let values: [Double]

    public init(values: [Double]) {
        self.values = values
    }

    public func toDictionary() -> [String: Double] {
        var dict: [String: Double] = [:]
        dict.reserveCapacity(Self.featureNames.count)
        for i in 0..<min(Self.featureNames.count, values.count) {
            let v = values[i]
            dict[Self.featureNames[i]] = v.isFinite ? v : 0.0
        }
        return dict
    }
}

public enum StyleSlotFeatureExtractor {
    private static func safe(_ x: Double) -> Double {
        x.isFinite ? x : 0.0
    }

    public static func extractFeatureRows(slots: [RichGridSlot], bpm: Double) -> [StyleSlotFeatureVector] {
        let n = slots.count
        guard n > 0 else { return [] }

        let bpmNorm = safe(max(40.0, min(220.0, bpm)) / 120.0)
        // Compute rolling ±4.0s mean of localRmsNorm via prefix sums
        var prefixRms = [Double](repeating: 0.0, count: n + 1)
        for i in 0..<n {
            prefixRms[i + 1] = prefixRms[i] + safe(slots[i].localRmsNorm)
        }

        var rows: [StyleSlotFeatureVector] = []
        rows.reserveCapacity(n)

        var winL = 0
        var winR = 0

        for i in 0..<n {
            let sl = slots[i]
            let t = sl.timeSeconds
            while winL < n && slots[winL].timeSeconds < t - 4.0 {
                winL += 1
            }
            while winR < n && slots[winR].timeSeconds <= t + 4.0 {
                winR += 1
            }
            let cnt4 = max(1, winR - winL)
            let localEnergyMean4s = (prefixRms[winR] - prefixRms[winL]) / Double(cnt4)

            let prevS = i > 0 ? safe(slots[i - 1].globalStrength) : safe(sl.globalStrength)
            let nextS = i + 1 < n ? safe(slots[i + 1].globalStrength) : safe(sl.globalStrength)
            let curS = safe(sl.globalStrength)
            let strengthLocalDiff = curS - 0.5 * (prevS + nextS)
            let isLocalStrengthPeak = (curS >= prevS && curS >= nextS && curS > 0.05) ? 1.0 : 0.0

            let prevEnv = i > 0 ? safe(slots[i - 1].envJump) : safe(sl.envJump)
            let nextEnv = i + 1 < n ? safe(slots[i + 1].envJump) : safe(sl.envJump)
            let envJumpLocalDiff = safe(sl.envJump) - 0.5 * (prevEnv + nextEnv)

            let prevFlux = i > 0 ? safe(slots[i - 1].lowFlux) : safe(sl.lowFlux)
            let nextFlux = i + 1 < n ? safe(slots[i + 1].lowFlux) : safe(sl.lowFlux)
            let lowFluxLocalDiff = safe(sl.lowFlux) - 0.5 * (prevFlux + nextFlux)

            let bIdx = sl.beatIndexInBar
            let isDb = sl.isDownbeat
            let values: [Double] = [
                sl.isBeat ? 1.0 : 0.0,
                isDb ? 1.0 : 0.0,
                bIdx == 0 ? 1.0 : 0.0,
                bIdx == 1 ? 1.0 : 0.0,
                bIdx == 2 ? 1.0 : 0.0,
                bIdx == 3 ? 1.0 : 0.0,
                (isDb && sl.phrase4Pos == 0) ? 1.0 : 0.0,
                (isDb && sl.phrase8Pos == 0) ? 1.0 : 0.0,
                curS,
                min(12.0, safe(sl.envJump)),
                min(10.0, safe(sl.localRatio)),
                min(2.0, safe(sl.localRmsNorm)),
                safe(sl.beatProb),
                safe(sl.downbeatProb),
                safe(sl.lowEnergy),
                safe(sl.midEnergy),
                safe(sl.highEnergy),
                safe(sl.lowFlux),
                safe(sl.midFlux),
                safe(sl.highFlux),
                safe(sl.spectralNovelty),
                min(8.0, safe(sl.rmsLift)),
                max(0.0, min(1.0, safe(sl.relativePosition))),
                bpmNorm,
                prevS,
                nextS,
                strengthLocalDiff,
                isLocalStrengthPeak,
                envJumpLocalDiff,
                lowFluxLocalDiff,
                localEnergyMean4s
            ]
            rows.append(StyleSlotFeatureVector(values: values))
        }
        return rows
    }

    /// Synthesizes fallback `RichGridSlot`s from legacy `AdaptiveGridSlot`s (for old saved projects without richSlots).
    public static func synthesizeRichSlots(from grid: [AdaptiveGridSlot], bpm: Double, durationSeconds: Double) -> [RichGridSlot] {
        guard !grid.isEmpty else { return [] }
        let safeDur = max(1.0, durationSeconds > 0 ? durationSeconds : (grid.last?.timeSeconds ?? 1.0))
        var curBar = 0
        var curBeat = -1
        var seenDb = false
        var out: [RichGridSlot] = []
        out.reserveCapacity(grid.count)
        for g in grid {
            let slotBeatIdx: Int
            if g.isBeat {
                if g.isDownbeat {
                    if seenDb { curBar += 1 } else { seenDb = true }
                    curBeat = 0
                } else {
                    curBeat = (curBeat < 0) ? 0 : ((curBeat + 1) % 4)
                }
                slotBeatIdx = curBeat
            } else {
                slotBeatIdx = -1
            }
            out.append(RichGridSlot(
                timeSeconds: g.timeSeconds,
                isBeat: g.isBeat,
                isDownbeat: g.isDownbeat,
                beatIndexInBar: slotBeatIdx,
                barIndex: curBar,
                phrase4Pos: curBar % 4,
                phrase8Pos: curBar % 8,
                globalStrength: g.globalStrength,
                envJump: g.envJump,
                localRatio: g.localRatio,
                localRmsNorm: g.localRmsNorm,
                beatProb: g.isBeat ? 0.78 : 0.15,
                downbeatProb: g.isDownbeat ? 0.78 : 0.08,
                lowEnergy: g.localRmsNorm,
                midEnergy: g.localRmsNorm * 0.85,
                highEnergy: g.localRmsNorm * 0.65,
                lowFlux: max(0.0, (g.envJump - 1.0) * 0.25),
                midFlux: max(0.0, (g.envJump - 1.0) * 0.20),
                highFlux: max(0.0, (g.envJump - 1.0) * 0.22),
                spectralNovelty: max(0.0, (g.localRatio - 1.0) * 0.35),
                rmsLift: max(0.0, (g.envJump - 1.0) * 0.5),
                musicConfidence: 0.85,
                isMusicSection: true,
                relativePosition: max(0.0, min(1.0, g.timeSeconds / safeDur))
            ))
        }
        return out
    }
}

/// Shared Dynamic Programming (Viterbi) sequence decoder used identically in both
/// held-out validation (`TrainStyleModelsCLI`) and live editing (`StyleCutterEngine`).
public enum StyleSequenceDecoder {
    public static func decodeCuts(
        slots: [RichGridSlot],
        probs: [Double],
        bpm: Double,
        prior: StylePacingPrior,
        sensitivity: Double
    ) -> [Double] {
        let n = slots.count
        guard n >= 2, probs.count == n else { return [] }

        let s = max(0.0, min(1.0, sensitivity))
        let beatPeriod = 60.0 / max(40.0, min(220.0, bpm))
        let baseRate = max(0.015, min(0.85, prior.baseCutRate))
        let eps = 1e-4

        // Sensitivity = 0.50 -> 1.0x exact learned natural pace
        // Sensitivity = 0.00 -> ~1.60x slower (longer shots)
        // Sensitivity = 1.00 -> ~0.62x faster (shorter shots)
        let paceScale = pow(2.0, (0.50 - s) * 1.35)
        let logitShift = (s - 0.50) * 0.90

        let minGapSec = max(0.20, min(prior.minGapSeconds * max(0.65, paceScale * 0.85), 1.5))
        let maxGapSec = max(minGapSec + 1.0, prior.maxGapSeconds * max(1.0, paceScale * 1.25))

        let baseLogOdds = log((baseRate + eps) / (1.0 - baseRate + eps))
        let dbRatio = max(0.4, min(3.5, prior.downbeatCutRate / max(0.01, baseRate)))
        let beatRatio = max(0.4, min(2.5, prior.beatCutRate / max(0.01, baseRate)))
        let subRatio = max(0.2, min(2.0, prior.subbeatCutRate / max(0.01, baseRate)))

        // Weight of duration Gaussian prior keeps pacing true to each style
        let durPriorWeight = 2.2
        let isFastStyle = (prior.profile == StyleProfile.reelSocial.rawValue || prior.profile == StyleProfile.spotRecap.rawValue)

        // Centered slot log-odds + mild MAP step cost proportional to class prior (baseLogOdds < 0)
        // so adding an extra cut is only rewarded when audio evidence + duration prior justify it.
        let stepBias = 0.48 * baseLogOdds
        var nodeScore = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            let p = max(eps, min(1.0 - eps, probs[i]))
            let lo = (log(p / (1.0 - p)) - baseLogOdds) * 0.70 + logitShift * 1.4
            let sl = slots[i]
            let alignBonus: Double
            if sl.isDownbeat {
                alignBonus = 0.35 * log(dbRatio)
            } else if sl.isBeat {
                alignBonus = 0.25 * log(beatRatio)
            } else {
                alignBonus = 0.35 * log(subRatio)
            }
            let phraseBonus = (sl.isDownbeat && sl.phrase4Pos == 0) ? 0.12 : ((sl.isDownbeat && sl.phrase8Pos == 0) ? 0.16 : 0.0)
            nodeScore[i] = lo + alignBonus + phraseBonus + stepBias
        }

        // First cut anchor: start at slot 0 or best early downbeat/strong slot within first 2.5s
        var firstCandidates: [Int] = []
        let firstWindowEnd = slots[0].timeSeconds + min(2.8, maxGapSec * 0.45)
        for i in 0..<n where slots[i].timeSeconds <= firstWindowEnd {
            firstCandidates.append(i)
        }
        if firstCandidates.isEmpty { firstCandidates = [0] }

        var dp = [Double](repeating: -Double.greatestFiniteMagnitude, count: n)
        var prev = [Int](repeating: -1, count: n)

        for i in firstCandidates {
            let earlyPenalty = 0.18 * (slots[i].timeSeconds - slots[0].timeSeconds)
            dp[i] = nodeScore[i] - earlyPenalty
        }

        // Choose energy tier prior based on local energy level
        func tierPrior(for rmsNorm: Double) -> StyleEnergyTierPrior {
            if rmsNorm < 0.42 {
                return prior.quietTier
            } else if rmsNorm < 0.78 {
                return prior.midTier
            } else {
                return prior.highTier
            }
        }

        // Prefix sums for fast segment mean energy between j and i
        var prefixRms = [Double](repeating: 0.0, count: n + 1)
        for i in 0..<n {
            prefixRms[i + 1] = prefixRms[i] + max(0.0, slots[i].localRmsNorm)
        }

        // Also allow dynamic programming transitions starting later if first window is quiet
        let minAllowedGap = max(0.20, min(0.45, minGapSec))

        for i in 1..<n {
            let ti = slots[i].timeSeconds
            let isStrongBurstSlot = probs[i] > min(0.92, baseRate * 1.55) && prior.burstContinueRate >= 0.18
            let effectiveMinGap = (isFastStyle && isStrongBurstSlot) ? max(0.20, minAllowedGap * 0.80) : minGapSec

            var bestScore = -Double.greatestFiniteMagnitude
            var bestPrev = -1

            // Walk backward while within maxGapSec (typically 4..28 slots -> O(N*K) very fast!)
            var j = i - 1
            while j >= 0 {
                let dt = ti - slots[j].timeSeconds
                if dt > maxGapSec * 1.25 {
                    break
                }
                if dt >= effectiveMinGap && dp[j] > -1e12 {
                    let beatsBetween = max(0.25, dt / beatPeriod)
                    let segMeanRms = (prefixRms[i + 1] - prefixRms[j]) / Double(max(1, i - j + 1))
                    let tier = tierPrior(for: segMeanRms)
                    let targetBeats = max(0.45, exp(tier.logDurMean) * paceScale)
                    let stdLog = max(0.26, min(0.85, tier.logDurStd))
                    let z = log(beatsBetween / targetBeats) / stdLog
                    var transScore = -durPriorWeight * 0.5 * z * z

                    // Mild burst bonus when both slots have strong elevated cut probability
                    if isFastStyle && isStrongBurstSlot && dt <= 2.2 * beatPeriod {
                        transScore += 0.35 * prior.burstContinueRate
                    }

                    // Soft penalty beyond p85/maxGap
                    if dt > maxGapSec {
                        let excess = (dt - maxGapSec) / max(0.5, maxGapSec * 0.25)
                        transScore -= 1.2 * excess * excess
                    }

                    let candidate = dp[j] + transScore + nodeScore[i]
                    if candidate > bestScore {
                        bestScore = candidate
                        bestPrev = j
                    }
                }
                j -= 1
            }

            // Fallback: if no predecessor fell within maxGapSec * 1.25, allow closest reachable earlier slot
            if bestPrev == -1 && i > 0 {
                var k = i - 1
                while k >= 0 {
                    if ti - slots[k].timeSeconds >= effectiveMinGap && dp[k] > -1e12 {
                        bestPrev = k
                        bestScore = dp[k] + nodeScore[i] - 2.0
                        break
                    }
                    k -= 1
                }
            }

            if bestScore > dp[i] {
                dp[i] = bestScore
                prev[i] = bestPrev
            }
        }

        // Pick best terminal cut near the end of the track (within final maxGapSec * 1.2)
        let lastT = slots[n - 1].timeSeconds
        let endWindowStart = lastT - max(2.5, maxGapSec * 1.2)
        var bestEndIdx = n - 1
        var bestEndScore = -Double.greatestFiniteMagnitude
        for i in stride(from: n - 1, through: 0, by: -1) {
            if slots[i].timeSeconds < endWindowStart && bestEndScore > -1e12 {
                break
            }
            if dp[i] > -1e12 {
                let tailPenalty = 0.08 * ((lastT - slots[i].timeSeconds) / max(1.0, beatPeriod))
                let sc = dp[i] - tailPenalty
                if sc > bestEndScore {
                    bestEndScore = sc
                    bestEndIdx = i
                }
            }
        }

        // Backtrack
        var cutIndices: [Int] = []
        var cur = bestEndIdx
        while cur >= 0 {
            cutIndices.append(cur)
            cur = prev[cur]
        }
        cutIndices.reverse()

        return cutIndices.map { slots[$0].timeSeconds }
    }
}
