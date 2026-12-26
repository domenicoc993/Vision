import CoreMedia
import Foundation

// MARK: - Comparison Data Models

public struct SmartCullFeatureProfile: Codable, Sendable {
    public let count: Int
    public let totalSeconds: Double
    public let avgAesNorm: Double?
    public let avgSharpNorm: Double?
    public let avgStabilityNorm: Double?
    public let avgExposureNorm: Double?
    public let avgFaceQuality: Double?
    public let categoryCounts: [String: Int]
}

public struct SmartCullMissedSegment: Codable, Sendable {
    public let fileName: String
    public let sourceIn: Double
    public let sourceOut: Double
    public let duration: Double
    public let manualPriority: Int?
    public let aiVerdict: String
    public let duplicateOfFile: String?
    public let duplicateDistance: Double?
    public let avgAesNorm: Double?
    public let avgSharpNorm: Double?
    public let avgStabilityNorm: Double?
    public let avgExposureNorm: Double?
    public let avgFaceQuality: Double?
    public let dominantCategory: String?
}

public struct SmartCullExtraSegment: Codable, Sendable {
    public let fileName: String
    public let sourceIn: Double
    public let sourceOut: Double
    public let duration: Double
    public let aiPriority: Int?
    public let category: String?
    public let aesNorm: Double?
    public let sharpNorm: Double?
    public let stabilityNorm: Double?
    public let exposureNorm: Double?
    public let bestFaceQuality: Double?
}

public struct SmartCullTierAccuracy: Codable, Sendable {
    public let tier: String
    public let aiClips: Int
    public let matchedClips: Int
    public let aiSeconds: Double
    public let matchedSeconds: Double
    public let clipPrecision: Double
    public let timePrecision: Double
}

public struct SmartCullComparisonResult: Codable, Sendable {
    public let generatedAt: String
    public let projectName: String
    public let aiTimelineName: String
    public let manualTimelineName: String
    public let hasDiagnosticReport: Bool
    public let reportId: UUID?

    public let aiUniqueFiles: Int
    public let manualUniqueFiles: Int
    public let commonFiles: Int
    public let filePrecision: Double
    public let fileRecall: Double
    public let fileF1: Double

    public let aiDurationSec: Double
    public let manualDurationSec: Double
    public let overlapDurationSec: Double
    public let timePrecision: Double
    public let timeRecall: Double
    public let timeF1: Double
    public let timeIoU: Double

    public let aiTierAccuracies: [SmartCullTierAccuracy]
    public let manualPriorityRecall: [String: Double]
    public let missedByReason: [String: Int]
    public let missedSecondsByReason: [String: Double]

    public let agreedProfile: SmartCullFeatureProfile
    public let missedByAIProfile: SmartCullFeatureProfile
    public let extraByAIProfile: SmartCullFeatureProfile

    public let missedSegments: [SmartCullMissedSegment]
    public let extraSegments: [SmartCullExtraSegment]
    public let recommendations: [String]

    public func formattedItalianSummary() -> String {
        var lines: [String] = []
        lines.append("CONFRONTO SELEZIONE AI vs MANUALE")
        lines.append("=================================")
        lines.append("Progetto:  \(projectName)")
        lines.append("AI:        \(aiTimelineName) (\(String(format: "%.1f min", aiDurationSec / 60.0)), \(aiUniqueFiles) file)")
        lines.append("Manuale:   \(manualTimelineName) (\(String(format: "%.1f min", manualDurationSec / 60.0)), \(manualUniqueFiles) file)")
        lines.append("Report AI: \(hasDiagnosticReport ? "collegato (diagnosi completa)" : "assente (solo confronto temporale)")")
        lines.append("")

        lines.append("METRICHE DI ACCORDO")
        lines.append("-------------------")
        lines.append(String(format: "File in comune:     %d  |  Precisione: %5.1f%%  |  Recall: %5.1f%%  |  F1: %5.1f%%",
                            commonFiles, filePrecision * 100, fileRecall * 100, fileF1 * 100))
        lines.append(String(format: "Sovrapposizione: %5.1fs |  Precisione: %5.1f%%  |  Recall: %5.1f%%  |  F1: %5.1f%%  |  IoU: %5.1f%%",
                            overlapDurationSec, timePrecision * 100, timeRecall * 100, timeF1 * 100, timeIoU * 100))
        lines.append("")

        if !aiTierAccuracies.isEmpty {
            lines.append("PRECISIONE PER FASCIA AI")
            lines.append("------------------------")
            for t in aiTierAccuracies {
                lines.append(String(format: "%@: %2d/%-2d clip (%5.1f%%)  |  %5.1f/%-5.1fs tempo (%5.1f%%)",
                                    t.tier, t.matchedClips, t.aiClips, t.clipPrecision * 100,
                                    t.matchedSeconds, t.aiSeconds, t.timePrecision * 100))
            }
            lines.append("")
        }

        if !manualPriorityRecall.isEmpty {
            lines.append("RECALL SULLE PRIORITÀ MANUALI")
            lines.append("-----------------------------")
            for key in manualPriorityRecall.keys.sorted() {
                lines.append(String(format: "%@: %5.1f%% recuperata dall'AI", key, (manualPriorityRecall[key] ?? 0) * 100))
            }
            lines.append("")
        }

        lines.append("MOTIVI DI ESCLUSIONE (Clip manuali mancate dall'AI: \(missedSegments.count))")
        lines.append("----------------------------------------------------------------")
        if missedByReason.isEmpty {
            lines.append("Nessuna clip manuale mancata dall'AI.")
        } else {
            for (reason, cnt) in missedByReason.sorted(by: { $0.value > $1.value }) {
                let sec = missedSecondsByReason[reason] ?? 0
                lines.append(String(format: "• %-30@ %3d clip (%5.1fs)", reason as NSString, cnt, sec))
            }
        }
        lines.append("")

        if hasDiagnosticReport {
            lines.append("PROFILO MEDIO FEATURE (0..1)")
            lines.append("----------------------------")
            lines.append(formatProfile("Concordate (OK)", agreedProfile))
            lines.append(formatProfile("Mancate dall'AI", missedByAIProfile))
            lines.append(formatProfile("Extra dell'AI", extraByAIProfile))
            lines.append("")
        }

        if !recommendations.isEmpty {
            lines.append("SUGGERIMENTI DI CALIBRAZIONE")
            lines.append("----------------------------")
            for rec in recommendations {
                lines.append("→ \(rec)")
            }
            lines.append("")
        }

        if !missedSegments.isEmpty {
            lines.append("PRIME CLIP MANUALI MANCATE DALL'AI (max 15)")
            lines.append("-------------------------------------------")
            for m in missedSegments.prefix(15) {
                var detail = String(format: "• %@  %.1f→%.1fs (%.1fs)  [%@]", m.fileName, m.sourceIn, m.sourceOut, m.duration, m.aiVerdict)
                if let a = m.avgAesNorm, let s = m.avgSharpNorm, let st = m.avgStabilityNorm {
                    detail += String(format: "  A:%.2f Sh:%.2f St:%.2f", a, s, st)
                }
                if let df = m.duplicateOfFile, let dd = m.duplicateDistance {
                    detail += String(format: "  (vs %@ d=%.2f)", df, dd)
                }
                lines.append(detail)
            }
            lines.append("")
        }

        if !extraSegments.isEmpty {
            lines.append("PRIME CLIP EXTRA SCELTE DALL'AI (max 15)")
            lines.append("----------------------------------------")
            for e in extraSegments.prefix(15) {
                let p = e.aiPriority.map { "P\($0)" } ?? "—"
                let cat = e.category ?? "—"
                var detail = String(format: "• %@  %.1f→%.1fs (%.1fs)  [%@ | %@]", e.fileName, e.sourceIn, e.sourceOut, e.duration, p, cat)
                if let a = e.aesNorm, let s = e.sharpNorm, let st = e.stabilityNorm {
                    detail += String(format: "  A:%.2f Sh:%.2f St:%.2f", a, s, st)
                }
                lines.append(detail)
            }
        }

        return lines.joined(separator: "\n")
    }

    private func formatProfile(_ title: String, _ p: SmartCullFeatureProfile) -> String {
        guard p.count > 0 else { return String(format: "%-18@ n=0", title as NSString) }
        let a = p.avgAesNorm.map { String(format: "%.2f", $0) } ?? "—"
        let sh = p.avgSharpNorm.map { String(format: "%.2f", $0) } ?? "—"
        let st = p.avgStabilityNorm.map { String(format: "%.2f", $0) } ?? "—"
        let ex = p.avgExposureNorm.map { String(format: "%.2f", $0) } ?? "—"
        let fq = p.avgFaceQuality.map { String(format: "%.2f", $0) } ?? "—"
        return String(format: "%-18@ n=%-3d (%5.0fs) | Aes:%@ Shp:%@ Stb:%@ Exp:%@ Face:%@",
                      title as NSString, p.count, p.totalSeconds, a, sh, st, ex, fq)
    }
}

// MARK: - Comparator Engine

public enum SmartCullComparator {
    private struct Segment {
        let key: String
        let mediaItemId: UUID
        let fileName: String
        let sourceIn: Double
        let sourceOut: Double
        let priority: Int?
        var duration: Double { max(0.0, sourceOut - sourceIn) }
    }

    private struct FeatureSample {
        let duration: Double
        let aes: Double?
        let sharp: Double?
        let stability: Double?
        let exposure: Double?
        let faceQuality: Double?
        let category: String?
    }

    public static func compare(
        aiTimeline: TimelineModel,
        manualTimeline: TimelineModel,
        report: SmartCullReport?
    ) -> SmartCullComparisonResult {
        let aiSegments = extractSegments(from: aiTimeline)
        let manualSegments = extractSegments(from: manualTimeline)

        // Build unified file key matcher: prefer mediaItemId when shared, else lowercased matchFileName
        let aiIds = Set(aiSegments.map(\.mediaItemId))
        let manualIds = Set(manualSegments.map(\.mediaItemId))
        let sharedIds = aiIds.intersection(manualIds)

        func matchKey(for seg: Segment) -> String {
            if sharedIds.contains(seg.mediaItemId) {
                return "id:\(seg.mediaItemId.uuidString)"
            }
            return "fn:\(seg.key)"
        }

        // Group intervals by key & merge overlaps
        var aiIntervals: [String: [(Double, Double)]] = [:]
        var manualIntervals: [String: [(Double, Double)]] = [:]
        for s in aiSegments { aiIntervals[matchKey(for: s), default: []].append((s.sourceIn, s.sourceOut)) }
        for s in manualSegments { manualIntervals[matchKey(for: s), default: []].append((s.sourceIn, s.sourceOut)) }
        aiIntervals = aiIntervals.mapValues(mergeIntervals)
        manualIntervals = manualIntervals.mapValues(mergeIntervals)

        // File-level metrics
        let aiFileKeys = Set(aiIntervals.keys)
        let manualFileKeys = Set(manualIntervals.keys)
        let commonFileKeys = aiFileKeys.intersection(manualFileKeys)
        let filePrec = aiFileKeys.isEmpty ? 0.0 : Double(commonFileKeys.count) / Double(aiFileKeys.count)
        let fileRec = manualFileKeys.isEmpty ? 0.0 : Double(commonFileKeys.count) / Double(manualFileKeys.count)
        let fileF1 = (filePrec + fileRec) > 0 ? (2.0 * filePrec * fileRec / (filePrec + fileRec)) : 0.0

        // Second-level temporal metrics
        let aiDur = aiIntervals.values.reduce(0.0) { $0 + totalLength($1) }
        let manualDur = manualIntervals.values.reduce(0.0) { $0 + totalLength($1) }
        var overlapDur = 0.0
        for key in commonFileKeys {
            overlapDur += overlapLength(aiIntervals[key] ?? [], manualIntervals[key] ?? [])
        }
        let unionDur = max(0.001, aiDur + manualDur - overlapDur)
        let timePrec = aiDur > 0.001 ? overlapDur / aiDur : 0.0
        let timeRec = manualDur > 0.001 ? overlapDur / manualDur : 0.0
        let timeF1 = (timePrec + timeRec) > 0 ? (2.0 * timePrec * timeRec / (timePrec + timeRec)) : 0.0
        let timeIoU = overlapDur / unionDur

        // AI tier accuracy (P1/P2/P3)
        var tierAccuracies: [SmartCullTierAccuracy] = []
        for tierVal in [1, 2, 3] {
            let tSegs = aiSegments.filter { $0.priority == tierVal }
            guard !tSegs.isEmpty else { continue }
            var matchedClips = 0
            var matchedSec = 0.0
            var totalSec = 0.0
            for s in tSegs {
                let d = s.duration
                totalSec += d
                let ov = overlapWithIntervals(s.sourceIn, s.sourceOut, manualIntervals[matchKey(for: s)] ?? [])
                matchedSec += ov
                if d > 0.01 && (ov / d) >= 0.20 {
                    matchedClips += 1
                }
            }
            tierAccuracies.append(SmartCullTierAccuracy(
                tier: "P\(tierVal)",
                aiClips: tSegs.count,
                matchedClips: matchedClips,
                aiSeconds: totalSec,
                matchedSeconds: matchedSec,
                clipPrecision: Double(matchedClips) / Double(tSegs.count),
                timePrecision: totalSec > 0.001 ? matchedSec / totalSec : 0.0
            ))
        }

        // Manual priority recall
        var manualPriorityRecall: [String: Double] = [:]
        for pVal in [1, 2, 3, 4] {
            let mSegs = manualSegments.filter { $0.priority == pVal }
            guard !mSegs.isEmpty else { continue }
            let mTot = mSegs.reduce(0.0) { $0 + $1.duration }
            let mOv = mSegs.reduce(0.0) { acc, s in
                acc + overlapWithIntervals(s.sourceIn, s.sourceOut, aiIntervals[matchKey(for: s)] ?? [])
            }
            manualPriorityRecall["P\(pVal)"] = mTot > 0.001 ? (mOv / mTot) : 0.0
        }

        // Lookup indexes in diagnostic report
        let candidateById = Dictionary(uniqueKeysWithValues: (report?.candidates ?? []).map { ($0.id, $0) })

        func findTrace(for seg: Segment) -> SmartCullClipTrace? {
            guard let traces = report?.clipTraces else { return nil }
            if let exact = traces.first(where: { $0.mediaItemId == seg.mediaItemId }) {
                return exact
            }
            return traces.first(where: { $0.matchFileName.lowercased() == seg.key })
        }

        func findOverlappingCandidate(for seg: Segment, statuses: Set<String>? = nil) -> SmartCullSubClipRecord? {
            guard let cands = report?.candidates else { return nil }
            var best: SmartCullSubClipRecord? = nil
            var bestOv = 0.0
            for c in cands {
                if let statuses = statuses, !statuses.contains(c.status) { continue }
                let idMatch = (c.mediaItemId == seg.mediaItemId)
                let fnMatch = (c.matchFileName.lowercased() == seg.key)
                guard idMatch || fnMatch else { continue }
                let ov = min(seg.sourceOut, c.sourceOut) - max(seg.sourceIn, c.sourceIn)
                if ov > bestOv {
                    bestOv = ov
                    best = c
                }
            }
            return best
        }

        func findRejectedClip(for seg: Segment) -> SmartCullRejectedClipRecord? {
            guard let rejs = report?.rejectedClips else { return nil }
            if let exact = rejs.first(where: { $0.mediaItemId == seg.mediaItemId }) { return exact }
            return rejs.first(where: { $0.matchFileName.lowercased() == seg.key })
        }

        func traceMetrics(for seg: Segment) -> (aes: Double?, sharp: Double?, stab: Double?, exp: Double?, faceQ: Double?, cat: String?) {
            guard let trace = findTrace(for: seg) else { return (nil, nil, nil, nil, nil, nil) }
            let inRange = trace.frames.filter { $0.timeSeconds >= seg.sourceIn - 0.5 && $0.timeSeconds <= seg.sourceOut + 0.5 }
            let sample = inRange.isEmpty ? trace.frames : inRange
            guard !sample.isEmpty else { return (nil, nil, nil, nil, nil, nil) }
            let n = Double(sample.count)
            let avgAes = sample.reduce(0.0) { $0 + $1.aesNorm } / n
            let avgShp = sample.reduce(0.0) { $0 + $1.sharpNorm } / n
            let avgStb = sample.reduce(0.0) { $0 + $1.stabilityNorm } / n
            let avgExp = sample.reduce(0.0) { $0 + $1.exposureNorm } / n
            let faces = sample.filter { $0.faceCount > 0 }.map(\.bestFaceQuality)
            let avgFace = faces.isEmpty ? nil : (faces.reduce(0.0, +) / Double(faces.count))
            var catCounts: [String: Int] = [:]
            for f in sample { catCounts[f.category, default: 0] += 1 }
            let domCat = catCounts.max(by: { $0.value < $1.value })?.key
            return (avgAes, avgShp, avgStb, avgExp, avgFace, domCat)
        }

        // Partition manual segments into agreed vs missed
        var agreedSamples: [FeatureSample] = []
        var missedSamples: [FeatureSample] = []
        var missedSegments: [SmartCullMissedSegment] = []
        var missedByReason: [String: Int] = [:]
        var missedSecondsByReason: [String: Double] = [:]

        for seg in manualSegments {
            let ov = overlapWithIntervals(seg.sourceIn, seg.sourceOut, aiIntervals[matchKey(for: seg)] ?? [])
            let ratio = seg.duration > 0.01 ? ov / seg.duration : 0.0
            let tm = traceMetrics(for: seg)

            if ratio >= 0.20 {
                agreedSamples.append(FeatureSample(
                    duration: seg.duration,
                    aes: tm.aes,
                    sharp: tm.sharp,
                    stability: tm.stab,
                    exposure: tm.exp,
                    faceQuality: tm.faceQ,
                    category: tm.cat
                ))
            } else {
                var verdict = report == nil ? "Esclusa dall'AI" : "Non analizzata"
                var dupOfFile: String? = nil
                var dupDist: Double? = nil

                if report != nil {
                    if let cand = findOverlappingCandidate(for: seg, statuses: ["duplicate", "rejected_low_score"]) {
                        if cand.status == "duplicate" {
                            verdict = "Doppione unito (FeaturePrint)"
                            if let wid = cand.isDuplicateOf, let win = candidateById[wid] {
                                dupOfFile = win.fileName
                            }
                            dupDist = cand.duplicateDistance
                        } else {
                            verdict = "Sotto soglia punteggio"
                        }
                    } else if let rc = findRejectedClip(for: seg) {
                        verdict = rc.reason
                    } else if findTrace(for: seg) != nil {
                        // Clip was analyzed, so this slice fell outside usable frame runs
                        verdict = "Frame sotto soglia qualitativa"
                    }
                }

                missedByReason[verdict, default: 0] += 1
                missedSecondsByReason[verdict, default: 0.0] += seg.duration
                missedSamples.append(FeatureSample(
                    duration: seg.duration,
                    aes: tm.aes,
                    sharp: tm.sharp,
                    stability: tm.stab,
                    exposure: tm.exp,
                    faceQuality: tm.faceQ,
                    category: tm.cat
                ))
                missedSegments.append(SmartCullMissedSegment(
                    fileName: seg.fileName,
                    sourceIn: seg.sourceIn,
                    sourceOut: seg.sourceOut,
                    duration: seg.duration,
                    manualPriority: seg.priority,
                    aiVerdict: verdict,
                    duplicateOfFile: dupOfFile,
                    duplicateDistance: dupDist,
                    avgAesNorm: tm.aes,
                    avgSharpNorm: tm.sharp,
                    avgStabilityNorm: tm.stab,
                    avgExposureNorm: tm.exp,
                    avgFaceQuality: tm.faceQ,
                    dominantCategory: tm.cat
                ))
            }
        }

        // Partition AI segments not kept by user (false positives / extras)
        var extraSamples: [FeatureSample] = []
        var extraSegments: [SmartCullExtraSegment] = []
        for seg in aiSegments {
            let ov = overlapWithIntervals(seg.sourceIn, seg.sourceOut, manualIntervals[matchKey(for: seg)] ?? [])
            let ratio = seg.duration > 0.01 ? ov / seg.duration : 0.0
            if ratio < 0.20 {
                let cand = findOverlappingCandidate(for: seg, statuses: ["P1", "P2", "P3"])
                let tm = traceMetrics(for: seg)
                let cat = cand?.category ?? tm.cat
                let aes = cand?.aesNorm ?? tm.aes
                let shp = cand?.sharpNorm ?? tm.sharp
                let stb = cand?.stabilityNorm ?? tm.stab
                let exp = cand?.exposureNorm ?? tm.exp
                let fq = cand.map { $0.faceCount > 0 ? $0.bestFaceQuality : nil } ?? tm.faceQ

                extraSamples.append(FeatureSample(
                    duration: seg.duration,
                    aes: aes,
                    sharp: shp,
                    stability: stb,
                    exposure: exp,
                    faceQuality: fq,
                    category: cat
                ))
                extraSegments.append(SmartCullExtraSegment(
                    fileName: seg.fileName,
                    sourceIn: seg.sourceIn,
                    sourceOut: seg.sourceOut,
                    duration: seg.duration,
                    aiPriority: seg.priority,
                    category: cat,
                    aesNorm: aes,
                    sharpNorm: shp,
                    stabilityNorm: stb,
                    exposureNorm: exp,
                    bestFaceQuality: fq
                ))
            }
        }

        missedSegments.sort { $0.duration > $1.duration }
        extraSegments.sort { ($0.aiPriority ?? 9, -$0.duration) < ($1.aiPriority ?? 9, -$1.duration) }

        let agreedProf = buildProfile(agreedSamples)
        let missedProf = buildProfile(missedSamples)
        let extraProf = buildProfile(extraSamples)

        // Generate actionable Italian calibration suggestions
        var recs: [String] = []
        if manualDur > 0 && aiDur > 0 {
            let ratioDiff = (manualDur - aiDur) / manualDur
            if ratioDiff > 0.25 {
                recs.append(String(format: "La selezione manuale è più lunga (%.1f min vs %.1f min AI): alza 'Obiettivo durata netta'.",
                                   manualDur / 60.0, aiDur / 60.0))
            } else if ratioDiff < -0.25 {
                recs.append(String(format: "La selezione manuale è più stretta (%.1f min vs %.1f min AI): riduci 'Obiettivo durata netta'.",
                                   manualDur / 60.0, aiDur / 60.0))
            }
        }
        let dupMissed = missedByReason["Doppione unito (FeaturePrint)"] ?? 0
        if missedSegments.count >= 4 && Double(dupMissed) / Double(missedSegments.count) >= 0.25 {
            recs.append("Molte clip che hai tenuto erano marcate come doppioni (\(dupMissed)/\(missedSegments.count)): prova 'Anti-doppioni: Leggero'.")
        }
        let blurMissed = missedByReason["Sfocata / Fuori fuoco"] ?? 0
        if blurMissed >= 2 {
            recs.append("\(blurMissed) clip manuali sono state scartate come sfocate (possibili macro/bokeh): il peso della nitidezza può essere abbassato.")
        }
        let moveMissed = missedByReason["Mossa / Strappo camera"] ?? 0
        if moveMissed >= 2 {
            recs.append("\(moveMissed) clip manuali sono state scartate per movimento camera: tolleri più panning/handheld del preset attuale.")
        }
        if let mAes = missedProf.avgAesNorm, let eAes = extraProf.avgAesNorm, mAes < eAes - 0.08 {
            recs.append(String(format: "Le clip mancate hanno estetica media più bassa (%.2f vs %.2f extra): privilegia criteri narrativi/categoria oltre all'estetica Apple.", mAes, eAes))
        }
        if let mShp = missedProf.avgSharpNorm, let eShp = extraProf.avgSharpNorm, mShp < eShp - 0.12 {
            recs.append(String(format: "Le clip mancate hanno nitidezza media più bassa (%.2f vs %.2f extra): verifica inquadrature bokeh/soggetti in movimento.", mShp, eShp))
        }
        if let mStb = missedProf.avgStabilityNorm, let eStb = extraProf.avgStabilityNorm, mStb < eStb - 0.12 {
            recs.append(String(format: "Le clip mancate sono più dinamiche/mosse (stabilità %.2f vs %.2f extra): riduci il peso stabilità se cerchi più ritmo.", mStb, eStb))
        }
        if let topExtraCat = extraProf.categoryCounts.max(by: { $0.value < $1.value }),
           extraProf.count >= 5,
           Double(topExtraCat.value) / Double(extraProf.count) >= 0.45 {
            recs.append("Tra le clip extra scelte dall'AI prevale '\(topExtraCat.key)' (\(topExtraCat.value)/\(extraProf.count)): puoi ridurre il peso di questa categoria.")
        }
        if recs.isEmpty && report != nil {
            recs.append("Allineamento equilibrato: esporta il JSON di confronto così possiamo ottimizzare i pesi su più eventi.")
        }

        return SmartCullComparisonResult(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            projectName: EditorProject.shared.projectName,
            aiTimelineName: aiTimeline.name,
            manualTimelineName: manualTimeline.name,
            hasDiagnosticReport: report != nil,
            reportId: report?.reportId,
            aiUniqueFiles: aiFileKeys.count,
            manualUniqueFiles: manualFileKeys.count,
            commonFiles: commonFileKeys.count,
            filePrecision: filePrec,
            fileRecall: fileRec,
            fileF1: fileF1,
            aiDurationSec: aiDur,
            manualDurationSec: manualDur,
            overlapDurationSec: overlapDur,
            timePrecision: timePrec,
            timeRecall: timeRec,
            timeF1: timeF1,
            timeIoU: timeIoU,
            aiTierAccuracies: tierAccuracies,
            manualPriorityRecall: manualPriorityRecall,
            missedByReason: missedByReason,
            missedSecondsByReason: missedSecondsByReason,
            agreedProfile: agreedProf,
            missedByAIProfile: missedProf,
            extraByAIProfile: extraProf,
            missedSegments: missedSegments,
            extraSegments: extraSegments,
            recommendations: recs
        )
    }

    // MARK: - Interval Helpers

    private static func extractSegments(from timeline: TimelineModel) -> [Segment] {
        var out: [Segment] = []
        for track in timeline.videoTracks {
            for clip in track.clips where clip.mediaItem.hasVideo {
                let sIn = CMTimeGetSeconds(clip.sourceIn)
                let sOut = CMTimeGetSeconds(clip.sourceOut)
                guard sOut - sIn > 0.05 else { continue }
                out.append(Segment(
                    key: clip.mediaItem.matchFileName.lowercased(),
                    mediaItemId: clip.mediaItem.id,
                    fileName: clip.mediaItem.name,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    priority: clip.priority
                ))
            }
        }
        return out
    }

    private static func mergeIntervals(_ raw: [(Double, Double)]) -> [(Double, Double)] {
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted { $0.0 < $1.0 }
        var merged: [(Double, Double)] = [sorted[0]]
        for iv in sorted.dropFirst() {
            let lastIdx = merged.count - 1
            if iv.0 <= merged[lastIdx].1 {
                merged[lastIdx].1 = max(merged[lastIdx].1, iv.1)
            } else {
                merged.append(iv)
            }
        }
        return merged
    }

    private static func totalLength(_ intervals: [(Double, Double)]) -> Double {
        intervals.reduce(0.0) { $0 + max(0.0, $1.1 - $1.0) }
    }

    private static func overlapLength(_ a: [(Double, Double)], _ b: [(Double, Double)]) -> Double {
        var sum = 0.0
        for ia in a {
            for ib in b {
                let lo = max(ia.0, ib.0)
                let hi = min(ia.1, ib.1)
                if hi > lo { sum += hi - lo }
            }
        }
        return sum
    }

    private static func overlapWithIntervals(_ sIn: Double, _ sOut: Double, _ intervals: [(Double, Double)]) -> Double {
        var sum = 0.0
        for iv in intervals {
            let lo = max(sIn, iv.0)
            let hi = min(sOut, iv.1)
            if hi > lo { sum += hi - lo }
        }
        return sum
    }

    private static func buildProfile(_ samples: [FeatureSample]) -> SmartCullFeatureProfile {
        guard !samples.isEmpty else {
            return SmartCullFeatureProfile(
                count: 0,
                totalSeconds: 0.0,
                avgAesNorm: nil,
                avgSharpNorm: nil,
                avgStabilityNorm: nil,
                avgExposureNorm: nil,
                avgFaceQuality: nil,
                categoryCounts: [:]
            )
        }
        func avg(_ vals: [Double?]) -> Double? {
            let present = vals.compactMap { $0 }
            guard !present.isEmpty else { return nil }
            return present.reduce(0.0, +) / Double(present.count)
        }
        var cats: [String: Int] = [:]
        for s in samples {
            if let c = s.category { cats[c, default: 0] += 1 }
        }
        return SmartCullFeatureProfile(
            count: samples.count,
            totalSeconds: samples.reduce(0.0) { $0 + $1.duration },
            avgAesNorm: avg(samples.map(\.aes)),
            avgSharpNorm: avg(samples.map(\.sharp)),
            avgStabilityNorm: avg(samples.map(\.stability)),
            avgExposureNorm: avg(samples.map(\.exposure)),
            avgFaceQuality: avg(samples.map(\.faceQuality)),
            categoryCounts: cats
        )
    }
}
