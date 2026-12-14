import AVFoundation
import Speech

/// Captures the microphone and transcribes it on-device with SpeechAnalyzer.
/// One analyzer per recording; the engine and model assets are reused.
@MainActor
final class Transcriber {
    enum Failure: LocalizedError {
        case unsupportedLocale, noAudioFormat, micDenied
        var errorDescription: String? {
            switch self {
            case .unsupportedLocale: "Speech model not available for this language"
            case .noAudioFormat: "No audio format"
            case .micDenied: "Microphone access denied"
            }
        }
    }

    /// Called from the audio thread with a 0...1 loudness value.
    nonisolated(unsafe) var onLevel: (@Sendable (Float) -> Void)?

    private let engine = AVAudioEngine()
    private var locale: Locale?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<String, Never>?
    private var startTask: Task<Void, Error>?

    /// Resolves the locale and downloads the on-device model if needed.
    func prepare() async throws {
        if locale != nil { return }
        var resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        if resolved == nil { resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let loc = resolved else { throw Failure.unsupportedLocale }
        let probe = SpeechTranscriber(locale: loc, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            try await request.downloadAndInstall()
        }
        locale = loc
    }

    static func ensureMicAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    @discardableResult
    func start() -> Task<Void, Error> {
        let task = Task { try await self.startNow() }
        startTask = task
        return task
    }

    private func startNow() async throws {
        guard await Self.ensureMicAccess() else { throw Failure.micDenied }
        try await prepare()
        let transcriber = SpeechTranscriber(locale: locale!, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let inputNode = engine.inputNode
        let micFormat = inputNode.outputFormat(forBus: 0)
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber], considering: micFormat) else { throw Failure.noAudioFormat }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        self.analyzer = analyzer

        resultsTask = Task {
            var text = ""
            do {
                for try await result in transcriber.results where result.isFinal {
                    text += String(result.text.characters)
                }
            } catch {}
            return text
        }

        // Start the mic first so the first words are buffered while the analyzer spins up.
        let converter = AVAudioConverter(from: micFormat, to: target)
        let levelCallback = onLevel
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: micFormat) { buffer, _ in
            levelCallback?(Self.level(of: buffer))
            if let converted = Self.convert(buffer, with: converter, to: target) {
                continuation.yield(AnalyzerInput(buffer: converted))
            }
        }
        engine.prepare()
        try engine.start()
        try await analyzer.start(inputSequence: stream)
    }

    /// Stops listening and returns the full transcript.
    func stop() async -> String {
        _ = try? await startTask?.value
        startTask = nil
        stopAudio()
        input?.finish()
        input = nil
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzer = nil
        let text = await resultsTask?.value ?? ""
        resultsTask = nil
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        let analyzer = self.analyzer
        let pending = startTask
        startTask = nil
        stopAudio()
        input?.finish()
        input = nil
        self.analyzer = nil
        resultsTask?.cancel()
        resultsTask = nil
        Task {
            _ = try? await pending?.value
            await analyzer?.cancelAndFinishNow()
        }
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter?,
                                            to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer.format == format ? buffer : nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }

    nonisolated private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        let db = 20 * log10(max(rms, 1e-6))
        return max(0, min(1, (db + 50) / 40))   // -50 dB → 0, -10 dB → 1
    }
}
