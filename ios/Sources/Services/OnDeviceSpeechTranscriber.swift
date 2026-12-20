import AVFoundation
import Observation
import Speech

@MainActor
@Observable
final class OnDeviceSpeechTranscriber {
    private(set) var transcript = ""
    private(set) var isRecording = false
    private(set) var errorMessage: String?

    @ObservationIgnored
    private let audioEngine = AVAudioEngine()

    @ObservationIgnored
    private let recognizer = SFSpeechRecognizer(locale: .current)

    @ObservationIgnored
    private var request: SFSpeechAudioBufferRecognitionRequest?

    @ObservationIgnored
    private var recognitionTask: SFSpeechRecognitionTask?

    func start() async throws {
        guard !isRecording else { return }
        guard await requestAuthorization() else {
            throw VoiceTranscriptionError.permissionDenied
        }
        guard let recognizer, recognizer.isAvailable else {
            throw VoiceTranscriptionError.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw VoiceTranscriptionError.onDeviceRecognitionUnavailable
        }

        stop()
        transcript = ""
        errorMessage = nil

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        self.request = request

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1_024,
            format: recordingFormat
        ) { buffer, _ in
            request.append(buffer)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                if let result {
                    self?.transcript = result.bestTranscription.formattedString
                }

                if let error {
                    self?.errorMessage = error.localizedDescription
                    self?.stop()
                } else if result?.isFinal == true {
                    self?.stop()
                }
            }
        }

        audioEngine.prepare()
        try audioEngine.start()
        isRecording = true
    }

    func stop() {
        guard isRecording || request != nil || recognitionTask != nil else {
            return
        }

        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }

        request?.endAudio()
        recognitionTask?.finish()
        request = nil
        recognitionTask = nil
        isRecording = false

        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private func requestAuthorization() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .authorized {
            return true
        }
        if status != .notDetermined {
            errorMessage = VoiceTranscriptionError.permissionDenied.localizedDescription
            return false
        }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { [weak self] status in
                Task { @MainActor in
                    let authorized = status == .authorized
                    if !authorized {
                        self?.errorMessage = VoiceTranscriptionError.permissionDenied.localizedDescription
                    }
                    continuation.resume(returning: authorized)
                }
            }
        }
    }
}

private enum VoiceTranscriptionError: LocalizedError {
    case permissionDenied
    case recognizerUnavailable
    case onDeviceRecognitionUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Allow microphone and Speech Recognition access to dictate a reply."
        case .recognizerUnavailable:
            "Speech recognition is temporarily unavailable."
        case .onDeviceRecognitionUnavailable:
            "On-device transcription is unavailable on this device. Use keyboard dictation instead."
        }
    }
}
