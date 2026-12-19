import Foundation
import AVFoundation
import AudioToolbox
import Accelerate

/// Errori specifici del motore nativo Apple `AUSoundIsolation`.
public enum AppleSoundIsolationError: LocalizedError {
    case unavailableOnHardware
    case emptyInput
    case invalidFormat
    case renderFailed(String)
    case silentOutput

    public var errorDescription: String? {
        switch self {
        case .unavailableOnHardware:
            return "Apple Neural (AUSoundIsolation) non è disponibile su questo Mac (richiede macOS 13+ Apple Silicon)."
        case .emptyInput:
            return "Nessun campione audio da elaborare."
        case .invalidFormat:
            return "Formato audio non valido per l'isolamento vocale."
        case .renderFailed(let msg):
            return "Elaborazione Apple Neural fallita: \(msg)"
        case .silentOutput:
            return "Apple Neural non supporta il rendering offline su questa configurazione audio. Seleziona il motore AI Studio 48 kHz (DeepFilterNet3)."
        }
    }
}

/// Wrapper offline per l'AudioUnit neurale nativo Apple `AUSoundIsolation` (`aufx` / `'vois'` / `appl`).
public enum AppleSoundIsolationProcessor {
    private static let subTypeVois: OSType = 0x766F6973 // 'vois'
    private static let maxRenderFrames: AVAudioFrameCount = 4096

    public static var componentDescription: AudioComponentDescription {
        AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: subTypeVois,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    }

    /// Verifica in sicurezza la presenza di `AUSoundIsolation` (evita crash su Mac Intel).
    public static var isAvailable: Bool {
        let matches = AVAudioUnitComponentManager.shared().components(matching: componentDescription)
        return !matches.isEmpty
    }

    /// Elabora canali PCM Float32 non-interleaved (tipicamente a 48 kHz) al 100% Wet,
    /// compensando la latenza interna per consentire Dry/Wet phase-coherent in timeline.
    public static func process(
        channels: [[Float]],
        sampleRate: Double,
        shouldCancel: () -> Bool = { false },
        progress: ((Double) -> Void)? = nil
    ) throws -> [[Float]] {
        guard isAvailable else {
            throw AppleSoundIsolationError.unavailableOnHardware
        }
        guard !channels.isEmpty, let frameCount = channels.first?.count, frameCount > 0 else {
            throw AppleSoundIsolationError.emptyInput
        }
        guard sampleRate.isFinite && sampleRate >= 8000 else {
            throw AppleSoundIsolationError.invalidFormat
        }

        // Processa mono/stereo direttamente; eventuali tracce > 2 canali a coppie/singoli.
        if channels.count <= 2 {
            return try processGroup(
                channels: channels,
                sampleRate: sampleRate,
                shouldCancel: shouldCancel,
                progress: progress
            )
        }

        var output = Array(repeating: [Float](), count: channels.count)
        var chIdx = 0
        while chIdx < channels.count {
            if shouldCancel() { throw CancellationError() }
            let endIdx = min(chIdx + 2, channels.count)
            let slice = Array(channels[chIdx..<endIdx])
            let baseProg = Double(chIdx) / Double(channels.count)
            let spanProg = Double(endIdx - chIdx) / Double(channels.count)
            let processed = try processGroup(
                channels: slice,
                sampleRate: sampleRate,
                shouldCancel: shouldCancel,
                progress: { p in progress?(baseProg + p * spanProg) }
            )
            for (offset, chData) in processed.enumerated() {
                output[chIdx + offset] = chData
            }
            chIdx = endIdx
        }
        return output
    }

    private static func processGroup(
        channels: [[Float]],
        sampleRate: Double,
        shouldCancel: () -> Bool,
        progress: ((Double) -> Void)?
    ) throws -> [[Float]] {
        let chCount = channels.count
        let inputFrames = channels[0].count
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(chCount),
            interleaved: false
        ) else {
            throw AppleSoundIsolationError.invalidFormat
        }

        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(inputFrames)) else {
            throw AppleSoundIsolationError.renderFailed("Impossibile allocare buffer di input.")
        }
        inputBuffer.frameLength = AVAudioFrameCount(inputFrames)
        if let floatData = inputBuffer.floatChannelData {
            for c in 0..<chCount {
                let copyCount = min(inputFrames, channels[c].count)
                channels[c].withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        floatData[c].update(from: base, count: copyCount)
                    }
                }
                if copyCount < inputFrames {
                    floatData[c].advanced(by: copyCount).initialize(repeating: 0, count: inputFrames - copyCount)
                }
            }
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let effect = AVAudioUnitEffect(audioComponentDescription: componentDescription)

        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxRenderFrames)
        } catch {
            throw AppleSoundIsolationError.renderFailed(error.localizedDescription)
        }

        engine.attach(player)
        engine.attach(effect)
        engine.connect(player, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)

        defer {
            player.stop()
            engine.stop()
            engine.disconnectNodeInput(effect)
            engine.disconnectNodeOutput(effect)
            engine.disconnectNodeOutput(player)
            engine.detach(effect)
            engine.detach(player)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            throw AppleSoundIsolationError.renderFailed(error.localizedDescription)
        }

        // Imposta Wet/Dry mix (ID 0) al 100% per ottenere lo stem completamente isolato.
        let status = AudioUnitSetParameter(effect.audioUnit, 0, kAudioUnitScope_Global, 0, 100.0, 0)
        if status != noErr {
            effect.auAudioUnit.parameterTree?.parameter(withAddress: 0)?.value = 100.0
        }

        let reportedLatency = max(0, Int((effect.auAudioUnit.latency * sampleRate).rounded()))
        let flushFrames = max(reportedLatency + 8192, 16384)
        let totalFramesToRender = inputFrames + flushFrames

        guard let silenceBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(flushFrames)) else {
            throw AppleSoundIsolationError.renderFailed("Impossibile allocare buffer di flush.")
        }
        silenceBuffer.frameLength = AVAudioFrameCount(flushFrames)
        if let floatData = silenceBuffer.floatChannelData {
            for c in 0..<chCount {
                vDSP_vclr(floatData[c], 1, vDSP_Length(flushFrames))
            }
        }

        guard let renderBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maxRenderFrames) else {
            throw AppleSoundIsolationError.renderFailed("Impossibile allocare buffer di rendering.")
        }

        player.scheduleBuffer(inputBuffer, at: nil, options: [])
        player.scheduleBuffer(silenceBuffer, at: nil, options: [])
        player.play()

        var renderedChannels = (0..<chCount).map { _ -> [Float] in
            var arr = [Float]()
            arr.reserveCapacity(totalFramesToRender)
            return arr
        }

        var renderedFrames = 0
        var lastReported = -1.0
        while renderedFrames < totalFramesToRender {
            if shouldCancel() {
                throw CancellationError()
            }
            let remaining = totalFramesToRender - renderedFrames
            let requestCount = min(Int(maxRenderFrames), remaining)
            let renderStatus = try engine.renderOffline(AVAudioFrameCount(requestCount), to: renderBuffer)
            switch renderStatus {
            case .success:
                let count = Int(renderBuffer.frameLength)
                guard count > 0 else {
                    renderedFrames = totalFramesToRender
                    break
                }
                if let ptrs = renderBuffer.floatChannelData {
                    for c in 0..<chCount {
                        let buf = UnsafeBufferPointer(start: ptrs[c], count: count)
                        renderedChannels[c].append(contentsOf: buf)
                    }
                }
                renderedFrames += count
                let frac = min(1.0, Double(renderedFrames) / Double(totalFramesToRender))
                if frac - lastReported >= 0.04 || frac >= 1.0 {
                    lastReported = frac
                    progress?(frac * 0.96)
                }
            case .insufficientDataFromInputNode:
                break
            case .cannotDoInCurrentContext:
                continue
            case .error:
                throw AppleSoundIsolationError.renderFailed("Stato di errore dal motore offline AVAudioEngine.")
            @unknown default:
                throw AppleSoundIsolationError.renderFailed("Stato di rendering sconosciuto.")
            }
        }

        let availableRendered = renderedChannels[0].count
        guard availableRendered > 0 else {
            throw AppleSoundIsolationError.silentOutput
        }

        // Verifica anti-silenzio prima della rifinitura di allineamento.
        let inRMS = maxRMS(channels: channels)
        let outRMS = maxRMS(channels: renderedChannels)
        if inRMS > 1e-4 && outRMS < 1e-7 {
            throw AppleSoundIsolationError.silentOutput
        }

        var trimOffset = reportedLatency
        if reportedLatency == 0 {
            let detected = estimatePositiveLag(dry: channels, wet: renderedChannels, sampleRate: sampleRate)
            if detected > 16 {
                trimOffset = detected
            }
        }
        trimOffset = max(0, min(trimOffset, max(0, availableRendered - 1)))

        var aligned = Array(repeating: [Float](repeating: 0, count: inputFrames), count: chCount)
        for c in 0..<chCount {
            let src = renderedChannels[c]
            let copyCount = max(0, min(inputFrames, src.count - trimOffset))
            if copyCount > 0 {
                aligned[c].replaceSubrange(0..<copyCount, with: src[trimOffset..<(trimOffset + copyCount)])
            }
        }
        progress?(1.0)
        return aligned
    }

    private static func maxRMS(channels: [[Float]]) -> Float {
        var peak: Float = 0
        for ch in channels where !ch.isEmpty {
            var rms: Float = 0
            vDSP_rmsqv(ch, 1, &rms, vDSP_Length(ch.count))
            if rms > peak { peak = rms }
        }
        return peak
    }

    /// Cross-correlazione normalizzata rapida (coarse step 8 + fine ±12) su finestra 1.5s a maggiore energia
    /// per recuperare il ritardo di lookahead nel caso in cui l'AU riporti `latency == 0` offline.
    private static func estimatePositiveLag(dry: [[Float]], wet: [[Float]], sampleRate: Double) -> Int {
        let dryLen = dry[0].count
        let wetLen = wet[0].count
        let maxLag = min(4096, max(0, wetLen - dryLen / 2))
        let winLen = min(Int(sampleRate * 1.5), dryLen)
        guard winLen >= 1024, maxLag >= 32 else { return 0 }

        let dryMono = monoMix(dry, length: dryLen)
        let wetMono = monoMix(wet, length: wetLen)

        // Trova finestra 1.5s con energia massima per evitare segmenti di silenzio.
        let step = max(winLen / 4, 1)
        var bestStart = 0
        var bestEnergy: Float = -1
        var start = 0
        while start + winLen <= dryLen {
            var energy: Float = 0
            dryMono.withUnsafeBufferPointer { ptr in
                vDSP_svesq(ptr.baseAddress! + start, 1, &energy, vDSP_Length(winLen))
            }
            if energy > bestEnergy {
                bestEnergy = energy
                bestStart = start
            }
            start += step
        }
        guard bestEnergy > 1e-4 else { return 0 }

        let dryNorm = sqrt(bestEnergy)
        let safeMaxLag = min(maxLag, wetLen - (bestStart + winLen))
        guard safeMaxLag >= 32 else { return 0 }

        var bestLag = 0
        var bestScore: Float = 0

        func score(at lag: Int) -> Float {
            var dot: Float = 0
            var wetEnergy: Float = 0
            dryMono.withUnsafeBufferPointer { dPtr in
                wetMono.withUnsafeBufferPointer { wPtr in
                    let dBase = dPtr.baseAddress! + bestStart
                    let wBase = wPtr.baseAddress! + bestStart + lag
                    vDSP_dotpr(dBase, 1, wBase, 1, &dot, vDSP_Length(winLen))
                    vDSP_svesq(wBase, 1, &wetEnergy, vDSP_Length(winLen))
                }
            }
            let denom = dryNorm * sqrt(max(wetEnergy, 1e-12))
            return denom > 1e-9 ? (dot / denom) : 0
        }

        var lag = 0
        while lag <= safeMaxLag {
            let s = score(at: lag)
            if s > bestScore {
                bestScore = s
                bestLag = lag
            }
            lag += 8
        }

        let fineStart = max(0, bestLag - 12)
        let fineEnd = min(safeMaxLag, bestLag + 12)
        for candidate in fineStart...fineEnd {
            let s = score(at: candidate)
            if s > bestScore {
                bestScore = s
                bestLag = candidate
            }
        }

        return bestScore > 0.35 ? bestLag : 0
    }

    private static func monoMix(_ channels: [[Float]], length: Int) -> [Float] {
        guard channels.count > 1 else {
            return Array(channels[0].prefix(length))
        }
        var mono = [Float](repeating: 0, count: length)
        let inv = 1.0 / Float(channels.count)
        for ch in channels {
            let n = min(length, ch.count)
            ch.withUnsafeBufferPointer { src in
                mono.withUnsafeMutableBufferPointer { dst in
                    var s = inv
                    vDSP_vsma(src.baseAddress!, 1, &s, dst.baseAddress!, 1, dst.baseAddress!, 1, vDSP_Length(n))
                }
            }
        }
        return mono
    }
}
