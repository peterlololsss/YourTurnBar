import AgentUI
import AVFoundation
import Speech

/// Our own speech-to-text. Only on this Mac: a language that needs a server is refused.
@MainActor
final class OwnDictation: DictationSource {
    struct Problem: LocalizedError { let errorDescription: String? }

    private var running: Recording?
    var isRunning: Bool { running != nil }

    /// Call it when the user switches the setting on. Returns words if it cannot work.
    static func askForPermission() async -> String? {
        // Asking without the texts in Info.plist would end the process.
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            return "Dictation works only in the packaged YourTurnBar app."
        }
        let speech = await withCheckedContinuation { answer in
            SFSpeechRecognizer.requestAuthorization { @Sendable in answer.resume(returning: $0) }
        }
        guard speech == .authorized else {
            return "Speech recognition access is required. Allow it in System Settings › Privacy & Security."
        }
        return await AVCaptureDevice.requestAccess(for: .audio)
            ? nil : "Microphone access is required. Allow it in System Settings › Privacy & Security."
    }

    func start(locale: String) -> AsyncThrowingStream<String, Error> {
        stop()
        return AsyncThrowingStream { stream in
            do {
                let recording = try Recording(locale: locale, stream: stream)
                running = recording
                stream.onTermination = { [weak self, weak recording] _ in
                    Task { @MainActor in
                        recording?.cancel()
                        if let self, self.running === recording { self.running = nil }
                    }
                }
            } catch { stream.finish(throwing: error) }
        }
    }

    /// The microphone is free at once. The last words may still follow in the stream for a moment.
    func stop() {
        running?.endAudio()
        running = nil
    }

    private final class Recording: @unchecked Sendable {
        private let engine = AVAudioEngine()
        private let request = SFSpeechAudioBufferRecognitionRequest()
        private var task: SFSpeechRecognitionTask?
        private var isRecording = false
        private var transcript = Transcript()

        @MainActor
        init(locale: String, stream: AsyncThrowingStream<String, Error>.Continuation) throws {
            guard SFSpeechRecognizer.authorizationStatus() == .authorized,
                AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            else {
                throw Problem(errorDescription: "Microphone or speech recognition access is missing.")
            }
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
                recognizer.supportsOnDeviceRecognition, recognizer.isAvailable
            else {
                throw Problem(errorDescription: "This Mac can’t recognize this language on the device.")
            }
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem(errorDescription: "No microphone is available.") }
            Self.connect(input, format, to: request)
            recognizer.queue = .main
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                if let result {
                    if let self {
                        stream.yield(
                            self.transcript.take(
                                result.bestTranscription.formattedString,
                                endsPhrase: result.speechRecognitionMetadata != nil))
                    }
                    if result.isFinal { stream.finish() }
                } else if error != nil {
                    // Also silence ends like this. Text that is already there stays in the input field.
                    if self?.transcript.isEmpty == false {
                        stream.finish()
                    } else {
                        stream.finish(throwing: Problem(errorDescription: "No speech was detected."))
                    }
                }
            }
            engine.prepare()
            do { try engine.start() } catch {
                input.removeTap(onBus: 0)
                task?.cancel()
                throw Problem(errorDescription: "The microphone can’t be opened.")
            }
            isRecording = true
        }

        /// Outside the main actor, because the audio thread calls the block.
        private nonisolated static func connect(
            _ input: AVAudioInputNode, _ format: AVAudioFormat,
            to request: SFSpeechAudioBufferRecognitionRequest
        ) {
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in request.append(buffer) }
        }

        @MainActor
        func endAudio() {
            guard isRecording else { return }
            isRecording = false
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            request.endAudio()
            // Without a final result the panel would wait forever.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.task?.cancel() }
        }

        @MainActor
        func cancel() {
            endAudio()
            task?.cancel()
        }
    }
}

/// On this Mac the recogniser may start again from nothing after a pause. Keeps what was said before.
struct Transcript {
    private var finished = ""
    private var current = ""
    private var phraseEnded = false
    var isEmpty: Bool { finished.isEmpty && current.isEmpty }

    mutating func take(_ text: String, endsPhrase: Bool) -> String {
        if phraseEnded, !text.hasPrefix(current) {
            let needsSpace = finished.last?.isASCII == true || current.last?.isASCII == true
            finished += current + (needsSpace ? " " : "")
        }
        // An empty last result must not wipe out the words.
        if !text.isEmpty { current = text }
        phraseEnded = endsPhrase
        return finished + current
    }
}
