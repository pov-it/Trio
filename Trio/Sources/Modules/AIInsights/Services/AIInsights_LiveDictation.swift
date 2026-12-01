import AVFoundation
import Foundation
import Speech

// MARK: - Live dictation

// Live, on-device dictation for the FoodFinder prompt. While the user talks, the text appears live in the
// prompt field. The whole clip is also written to a file, so one full transcription pass can replace the live
// text once the user stops. That pass is more coherent than the stitched live results and has no length cutoff.
//
// iOS 26 and later use SpeechAnalyzer / SpeechTranscriber (on-device model, no time limit). Earlier systems use
// SFSpeechRecognizer with on-device recognition where the device supports it, and restart the recognition
// request whenever the system ends it, so nothing that was said is lost on long recordings.

extension AIInsights {
    /// Hands microphone buffers from the audio thread to the clip file and to the live recognizer.
    final class DictationAudioSink: @unchecked Sendable {
        private let lock = NSLock()
        private var file: AVAudioFile?
        private var consumer: ((AVAudioPCMBuffer) -> Void)?

        func open(file: AVAudioFile?) {
            lock.lock()
            self.file = file
            lock.unlock()
        }

        func setConsumer(_ consumer: ((AVAudioPCMBuffer) -> Void)?) {
            lock.lock()
            self.consumer = consumer
            lock.unlock()
        }

        func write(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            let file = file
            let consumer = consumer
            lock.unlock()
            if let file {
                try? file.write(from: buffer)
            }
            consumer?(buffer)
        }

        /// Releasing the file finishes writing it.
        func close() {
            lock.lock()
            file = nil
            consumer = nil
            lock.unlock()
        }
    }

    /// Runs a claim only once, for callbacks that can fire more than once.
    final class DictationOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    enum DictationError: LocalizedError {
        case microphoneDenied
        case speechDenied
        case unavailable
        case noInput

        var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return String(localized: "Microphone permission is required for dictation.", comment: "Microphone permission error")
            case .speechDenied:
                return String(localized: "Speech recognition permission is required for dictation.", comment: "Speech permission error")
            case .unavailable:
                return String(localized: "Speech recognition is not available right now.", comment: "Dictation unavailable error")
            case .noInput:
                return String(localized: "No microphone input is available.", comment: "Dictation no input error")
            }
        }
    }

    // MARK: SFSpeechRecognizer fallback

    /// Live recognition for systems before iOS 26. The system ends a recognition request after about a minute,
    /// so a finished or failed request is stored and a new one starts on the same audio.
    final class SFLiveTranscriber: @unchecked Sendable {
        private let recognizer: SFSpeechRecognizer
        private let onText: @Sendable (String) -> Void
        private let onFailure: @Sendable () -> Void
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var task: SFSpeechRecognitionTask?
        private var committed = ""
        private var current = ""
        private var running = false
        private var failures = 0
        private var generation = 0
        private var requestStarted = Date()

        init?(locale: Locale, onText: @escaping @Sendable (String) -> Void, onFailure: @escaping @Sendable () -> Void) {
            guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
                return nil
            }
            self.recognizer = recognizer
            self.onText = onText
            self.onFailure = onFailure
        }

        func start() {
            lock.lock()
            running = true
            lock.unlock()
            beginRequest()
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            let request = request
            lock.unlock()
            request?.append(buffer)
        }

        func finish() {
            lock.lock()
            running = false
            let request = request
            let task = task
            lock.unlock()
            request?.endAudio()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                task?.cancel()
            }
        }

        private func beginRequest() {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            lock.lock()
            generation += 1
            let current = generation
            self.request = request
            requestStarted = Date()
            lock.unlock()

            let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                self?.handle(result: result, error: error, generation: current)
            }
            lock.lock()
            self.task = task
            lock.unlock()
        }

        private func handle(result: SFSpeechRecognitionResult?, error: Error?, generation: Int) {
            lock.lock()
            guard generation == self.generation else {
                lock.unlock()
                return
            }
            var publish: String?
            var restart = false
            var giveUp = false
            if let result {
                current = result.bestTranscription.formattedString
                publish = Self.join(committed, current)
                if result.isFinal {
                    committed = Self.join(committed, current)
                    current = ""
                    restart = running
                }
            } else if error != nil {
                committed = Self.join(committed, current)
                current = ""
                if running {
                    // An error right after a start counts as a failure; silence timeouts later do not.
                    if Date().timeIntervalSince(requestStarted) < 1.0 {
                        failures += 1
                    } else {
                        failures = 0
                    }
                    if failures > 3 {
                        giveUp = true
                    } else {
                        restart = true
                    }
                }
            }
            lock.unlock()

            if let publish {
                onText(publish)
            }
            if restart {
                beginRequest()
            } else if giveUp {
                onFailure()
            }
        }

        static func join(_ first: String, _ second: String) -> String {
            let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
            if a.isEmpty { return b }
            if b.isEmpty { return a }
            return a + " " + b
        }
    }

    // MARK: SpeechAnalyzer (iOS 26+)

    @available(iOS 26.0, *)
    final class AnalyzerLiveTranscriber: @unchecked Sendable {
        private let transcriber: SpeechTranscriber
        private let analyzer: SpeechAnalyzer
        private let format: AVAudioFormat
        private let builder: AsyncStream<AnalyzerInput>.Continuation
        private let lock = NSLock()
        private var converter: AVAudioConverter?
        private var resultsTask: Task<Void, Never>?

        private init(
            transcriber: SpeechTranscriber,
            analyzer: SpeechAnalyzer,
            format: AVAudioFormat,
            builder: AsyncStream<AnalyzerInput>.Continuation
        ) {
            self.transcriber = transcriber
            self.analyzer = analyzer
            self.format = format
            self.builder = builder
        }

        /// Returns nil when the language is not supported on this device.
        static func make(locale: Locale, onText: @escaping @Sendable (String) -> Void) async throws -> AnalyzerLiveTranscriber? {
            guard SpeechTranscriber.isAvailable,
                  let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
            else { return nil }
            let transcriber = SpeechTranscriber(
                locale: supported,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )
            try await DictationFileTranscriber.ensureAssets(for: transcriber)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                return nil
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (sequence, builder) = AsyncStream<AnalyzerInput>.makeStream()
            let live = AnalyzerLiveTranscriber(transcriber: transcriber, analyzer: analyzer, format: format, builder: builder)
            live.resultsTask = Task {
                var finalized = ""
                do {
                    for try await result in transcriber.results {
                        let piece = String(result.text.characters)
                        if result.isFinal {
                            finalized += piece
                            onText(finalized)
                        } else {
                            onText(finalized + piece)
                        }
                    }
                } catch {}
            }
            try await analyzer.start(inputSequence: sequence)
            return live
        }

        /// Called on the audio thread, one buffer at a time.
        func append(_ buffer: AVAudioPCMBuffer) {
            guard let converted = convert(buffer) else { return }
            builder.yield(AnalyzerInput(buffer: converted))
        }

        func finish() async {
            builder.finish()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [analyzer] in
                    try? await analyzer.finalizeAndFinishThroughEndOfInput()
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                }
                await group.next()
                group.cancelAll()
            }
            resultsTask?.cancel()
        }

        private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            lock.lock()
            defer { lock.unlock() }
            if converter == nil || converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: format)
            }
            guard let converter else { return nil }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error || conversionError != nil { return nil }
            return output
        }
    }

    // MARK: Full-clip transcription

    /// One pass over the whole recorded clip. On-device where possible.
    enum DictationFileTranscriber {
        static func transcribe(fileAt url: URL, locale: Locale = .current) async throws -> String {
            if #available(iOS 26.0, *) {
                if let text = try? await transcribeWithAnalyzer(url, locale: locale), !text.isEmpty {
                    return text
                }
            }
            return try await transcribeWithRecognizer(url, locale: locale)
        }

        @available(iOS 26.0, *)
        static func ensureAssets(for transcriber: SpeechTranscriber) async throws {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        }

        @available(iOS 26.0, *)
        private static func transcribeWithAnalyzer(_ url: URL, locale: Locale) async throws -> String {
            guard SpeechTranscriber.isAvailable,
                  let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
            else { throw DictationError.unavailable }
            let transcriber = SpeechTranscriber(
                locale: supported,
                transcriptionOptions: [],
                reportingOptions: [],
                attributeOptions: []
            )
            try await ensureAssets(for: transcriber)
            let collector = Task { () -> String in
                var text = ""
                for try await result in transcriber.results {
                    text += String(result.text.characters)
                }
                return text
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let file = try AVAudioFile(forReading: url)
            if let lastSample = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await collector.value
        }

        private static func transcribeWithRecognizer(_ url: URL, locale: Locale) async throws -> String {
            guard await LiveDictationSession.requestSpeechAuthorization() else { throw DictationError.speechDenied }
            guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
                throw DictationError.unavailable
            }
            return try await withCheckedThrowingContinuation { continuation in
                let request = SFSpeechURLRecognitionRequest(url: url)
                request.shouldReportPartialResults = false
                request.taskHint = .dictation
                if recognizer.supportsOnDeviceRecognition {
                    request.requiresOnDeviceRecognition = true
                }
                let once = DictationOnce()
                recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        if once.claim() {
                            continuation.resume(returning: result.bestTranscription.formattedString)
                        }
                    } else if let error {
                        if once.claim() {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    // MARK: Session

    /// One dictation: microphone, live recognizer and the clip file. Main-actor owned; audio arrives through
    /// `DictationAudioSink`.
    @MainActor
    final class LiveDictationSession {
        /// The whole transcript so far, as the recognizer last reported it.
        var onText: ((String) -> Void)?
        private(set) var latestTranscript = ""
        private(set) var failureMessage: String?
        private(set) var audioURL: URL?

        private let engine = AVAudioEngine()
        private let sink = DictationAudioSink()
        private var fallbackTranscriber: SFLiveTranscriber?
        private var analyzerTranscriber: AnyObject?
        private var isRunning = false
        private var isClosed = false

        nonisolated static func requestSpeechAuthorization() async -> Bool {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }

        nonisolated static func requestMicrophone() async -> Bool {
            await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }

        func start() async -> Bool {
            guard await Self.requestMicrophone() else {
                failureMessage = DictationError.microphoneDenied.errorDescription
                return false
            }

            let locale = Locale.current
            let deliver: @Sendable (String) -> Void = { [weak self] text in
                Task { @MainActor in self?.receive(text) }
            }

            var usingAnalyzer = false
            if #available(iOS 26.0, *) {
                if let live = try? await AnalyzerLiveTranscriber.make(locale: locale, onText: deliver) {
                    analyzerTranscriber = live
                    sink.setConsumer { buffer in live.append(buffer) }
                    usingAnalyzer = true
                }
            }

            if !usingAnalyzer {
                guard await Self.requestSpeechAuthorization() else {
                    failureMessage = DictationError.speechDenied.errorDescription
                    return false
                }
                guard let fallback = SFLiveTranscriber(locale: locale, onText: deliver, onFailure: {}) else {
                    failureMessage = DictationError.unavailable.errorDescription
                    return false
                }
                fallbackTranscriber = fallback
                sink.setConsumer { buffer in fallback.append(buffer) }
                fallback.start()
            }

            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement, options: .duckOthers)
                try session.setActive(true, options: .notifyOthersOnDeactivation)

                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noInput }

                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("foodfinder-dictation-\(UUID().uuidString).wav")
                let fileSettings: [String: Any] = [
                    AVFormatIDKey: Int(kAudioFormatLinearPCM),
                    AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: Int(format.channelCount),
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false
                ]
                sink.open(file: try? AVAudioFile(
                    forWriting: url,
                    settings: fileSettings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                ))
                audioURL = url

                let sink = sink
                input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                    sink.write(buffer)
                }
                engine.prepare()
                try engine.start()
                isRunning = true
                return true
            } catch {
                failureMessage = error.localizedDescription
                await tearDown()
                return false
            }
        }

        /// Stops the microphone, lets the live recognizer settle and returns the recorded clip.
        func stop() async -> URL? {
            await tearDown()
            return audioURL
        }

        private func tearDown() async {
            if isRunning {
                isRunning = false
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
            }
            sink.close()
            if #available(iOS 26.0, *), let live = analyzerTranscriber as? AnalyzerLiveTranscriber {
                await live.finish()
            }
            analyzerTranscriber = nil
            fallbackTranscriber?.finish()
            fallbackTranscriber = nil
            isClosed = true
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }

        private func receive(_ text: String) {
            guard !isClosed else { return }
            latestTranscript = text
            onText?(text)
        }
    }
}
