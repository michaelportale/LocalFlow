import AVFoundation

/// One recording's microphone. Tests replace it, so only `EngineMicrophone` touches hardware.
@MainActor
protocol Microphone: AnyObject {
    var isRunning: Bool { get }
    /// The input's own format, or an error when there is no usable input.
    func open() throws -> AVAudioFormat
    /// `onBuffer` runs on the audio thread. `onConfigurationChange` means the microphone has already stopped.
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onConfigurationChange: @escaping @MainActor () -> Void) throws
    func stop()
}

@MainActor
final class EngineMicrophone: Microphone {
    private var engine: AVAudioEngine?
    private var format: AVAudioFormat?
    private var hasTap = false
    private var observer: NSObjectProtocol?
    var isRunning: Bool { engine?.isRunning == true }

    func open() throws -> AVAudioFormat {
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw LocalFlowError.message("No usable microphone. Check the system sound input.")
        }
        self.engine = engine
        self.format = format
        return format
    }

    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onConfigurationChange: @escaping @MainActor () -> Void) throws {
        guard let engine else { throw LocalFlowError.message("The microphone is not open.") }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format == self.format else { throw LocalFlowError.message("The microphone changed while starting. Try again.") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in onBuffer(buffer) }
        hasTap = true
        engine.prepare()
        try engine.start()
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            // The engine waits for this handler, so releasing it here can deadlock. Leave the handler first.
            Task { @MainActor in onConfigurationChange() }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        if hasTap { engine?.inputNode.removeTap(onBus: 0); hasTap = false }
    }
}
