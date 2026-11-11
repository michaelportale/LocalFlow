import AVFoundation

// Used only on the audio tap's serial callback. Each output owns its samples.
final class AudioConversion {
    private let converter: AVAudioConverter
    private let lock = NSLock()
    let outputFormat: AVAudioFormat

    init(from input: AVAudioFormat, to output: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: input, to: output) else {
            throw LocalFlowError.message("Cannot convert the microphone format for speech recognition.")
        }
        self.converter = converter
        outputFormat = output
        converter.primeMethod = .none
    }

    func convert(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        lock.lock()
        defer { lock.unlock() }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * outputFormat.sampleRate / input.format.sampleRate)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw LocalFlowError.message("Could not allocate an audio buffer.")
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error else { throw LocalFlowError.message("Audio conversion failed.") }
        return output
    }

    func flush() throws -> AVAudioPCMBuffer {
        lock.lock()
        defer { lock.unlock() }
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096) else {
            throw LocalFlowError.message("Could not allocate the final audio buffer.")
        }
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            state.pointee = .endOfStream
            return nil
        }
        if let error { throw error }
        guard status != .error else { throw LocalFlowError.message("Could not finalize microphone audio.") }
        return output
    }
}

enum LocalFlowError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}
