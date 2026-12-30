import AppKit

// Use the real app controller and windows; replace only microphone/model I/O.
@MainActor
final class Dictation {
    var session = DictationSession()
    var onChange: (() -> Void)?
    var onComplete: ((DeliveredTranscript) -> Void)?
    let finisher = TranscriptFinisher()
    var releasedAt: ContinuousClock.Instant?
    var keepsAudio: () -> Bool = { false }
    var lastAudio: [Float]?
    var lastRecognitionMs: Double?
    var message = "Local model: ready · Microphone: allowed\nAutomatic insertion: allowed"
    var microphoneIsOn = false
    var modelIsReady = true
    var modelStatusMessage = "Ready"
    var startCount = 0
    func refreshStatus() { onChange?() }
    func downloadModel() {}
    func start() { startCount += 1; _ = session.start(); onChange?() }
    func stop() { _ = session.stop(); onChange?() }
    func cancel(reason: String = "") { session.cancel(); onChange?() }
    func suspend(untilWake: Bool = false) { cancel() }
    var willFinishEarly: (() -> Void)?
    @discardableResult func resume(afterWake: Bool = false) -> Bool { refreshStatus(); return true }
    var canRetry = false
    var microphoneChanged = false
    var retryCount = 0
    func retry() { retryCount += 1; _ = session.start(); _ = session.stop(); onChange?() }
    func interrupt(_ text: String) { session.cancel(); message = text; onChange?() }
    func vocabularyDidChange() {}
    func recognizerDidChange() {}
    func downloadParakeet() {}
    func show(_ text: String) { message = text; onChange?() }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = app.windows.first { $0.title == "LocalFlow" }!
    func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
    precondition(window.appearance?.name == .darkAqua && !window.isOpaque, "Smoked glass is scoped to LocalFlow's window")
    let glass = window.contentView as! NSGlassEffectView
    precondition(glass.contentView != nil && glass.style == .regular, "Actual layout belongs inside the adaptive native glass")
    let initialElements = descendants(glass)
    let initialReceipt = initialElements.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "deliveryResult" }!
    precondition(["Last dictation", "Finish setup to dictate"].contains(initialReceipt.stringValue), "The empty state must not expose a raw setup summary as a result")
    let initialCopy = initialElements.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "copyTranscript" }!
    precondition(!initialCopy.isEnabled, "No recovery action is offered before a transcript exists")
    let toggles = initialElements.compactMap { $0 as? NSButton }
    precondition(toggles.first { $0.identifier?.rawValue == "cleanupToggle" }?.state == .on && toggles.first { $0.identifier?.rawValue == "boostToggle" }?.state == .on,
                 "Setup checkboxes show the registered defaults on first launch")
    precondition(initialElements.contains { $0.identifier?.rawValue == "transcriptSurface" }, "Recovery text has a distinct readable inset")
    window.orderOut(nil)
    delegate.toggle()
    precondition(!window.isVisible, "Dictation must never open the settings/transcript window")
    _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
    precondition(window.isVisible, "Explicitly reopening the app must still show settings")
    let view = window.contentView!
    let elements = descendants(view)
    let tabs = elements.compactMap { $0 as? NSSegmentedControl }.first!
    let testButton = elements.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "microphoneTest" }!
    precondition(testButton.title == "Test microphone…", "Preview must be clearly separate from external dictation")
    precondition(elements.contains { $0.identifier?.rawValue == "brandIcon" }, "The installed logo belongs in the utility header")
    let version = elements.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "appVersion" }!
    precondition(version.stringValue.hasPrefix("LocalFlow "), "Setup identifies the running build")
    precondition(window.styleMask.contains(.resizable), "Long results and setup need a resizable window")
    window.setContentSize(window.contentMinSize)
    for (index, name) in ["dictation", "vocabulary", "setup"].enumerated() {
        tabs.selectedSegment = index
        _ = app.sendAction(tabs.action!, to: tabs.target, from: tabs)
        view.layoutSubtreeIfNeeded()
        let section = descendants(view).compactMap { $0 as? NSScrollView }.first { $0.identifier?.rawValue == "\(name)Section" }!
        precondition(!section.isHidden, "The selected section is visible")
        let document = section.documentView!
        precondition(document.isFlipped, "Scrollable content opens from the top")
        precondition(document.frame.height > 0, "Section content determines the scroll extent")
        precondition(abs(document.frame.width - section.contentView.bounds.width) < 1, "Content fits the available width at minimum window size")
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/localflow-\(name).png"))
    }
    let retry = descendants(view).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "retryRecording" }!
    let receipt = descendants(view).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "deliveryResult" }!
    precondition(retry.isHidden, "Retry is offered only when a recording was kept")
    let dictation = delegate.dictation
    dictation.cancel()
    delegate.toggle()
    dictation.canRetry = true
    dictation.interrupt("Stopped because this Mac locked or slept. " + keptRecordingNote)
    precondition(!retry.isHidden && retry.isEnabled, "A kept recording can be retried from the window")
    window.orderOut(nil)
    retry.performClick(nil)
    precondition(dictation.retryCount == 1 && window.isVisible, "Retry shows the window its text will appear in")
    precondition(!retry.isEnabled, "Retry cannot run twice at once")
    let id = dictation.session.id!
    _ = dictation.session.complete(id: id, text: "saved words")
    dictation.canRetry = false
    dictation.onChange?()
    dictation.onComplete?(DeliveredTranscript(raw: "saved words", text: "saved words", edits: [], modelNote: nil))
    precondition(receipt.stringValue == "Recording recovered. Nothing was inserted; use Copy text.", "Recovered words are shown, never pasted: \(receipt.stringValue)")
    precondition(retry.isHidden, "Retry disappears once the words are back")
    delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    print("PASS: dictation leaves settings hidden; explicit reopen shows settings; compact tabs fit minimum width, build label present, native UI rendered; no microphone/model I/O")
}
