import AppKit
import AVFoundation
import ApplicationServices
import Carbon
import Speech

private final class SectionDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let dictation = Dictation()
    private let insertion = TextInsertion()
    private let keys = DictationKeyMonitor()
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private let status = NSTextField(wrappingLabelWithString: "")
    private let transcript = NSTextView()
    private let transcriptParagraph = NSMutableParagraphStyle()
    private let accentColor = NSColor(srgbRed: 0.8, green: 1, blue: 0.275, alpha: 1)
    private var toggleButton: NSButton!
    private var copyButton: NSButton!
    private var cancelButton: NSButton!
    private var toggleItem: NSMenuItem!
    private var copyItem: NSMenuItem!
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var hotkeyStatus: OSStatus = -1
    private var observers: [NSObjectProtocol] = []
    private var microphoneIndicator: MicrophoneIndicator!
    private var previousPhase: DictationSession.Phase = .idle
    private var isPreview = false
    private var handsFree = false
    private var quietIdle = false
    private var recoveredText = ""
    private var lastDelivery: DeliveredTranscript?
    private var cleanupConfig = TranscriptCleanup()
    private var lastResultMessage: String?
    private var copyOriginalButton: NSButton!
    private var retryButton: NSButton!
    private var retryItem: NSMenuItem!
    /// The current session re-transcribes a kept recording; its words are shown here, never pasted.
    private var isRetry = false
    /// What to say after unlocking when a recording was interrupted while nobody could see the notice.
    private var keptWhileAway: String?
    private let editsSummary = NSTextField(wrappingLabelWithString: "")
    private let correctionsEditor = NSTextView()
    private let correctionsStatus = NSTextField(wrappingLabelWithString: "")
    private var cleanupToggle: NSButton!
    private static let cleanupDefaultsKey = "cleanupEnabled"
    private static let learnDefaultsKey = "learnFromEdits"
    private var archive = DictationArchive()
    private var archiveID: String?
    private var archiveToggle: NSButton!
    private var boostToggle: NSButton!
    private var boostDownload: NSButton!
    private var learnToggle: NSButton!
    private let archiveStatus = NSTextField(wrappingLabelWithString: "")
    private let suggestionsStatus = NSTextField(wrappingLabelWithString: "")
    private var suggestionsButtons: NSStackView!
    private var sections: [NSView] = []
    private var tabs: NSSegmentedControl!
    private let readiness = NSTextField(labelWithString: "Checking setup…")
    private let destination = NSTextField(labelWithString: "Click a text field in any app, then hold Right Option.")
    private let emptyTranscript = NSTextField(wrappingLabelWithString: "Your last transcript will appear here.")
    private let vocabularyEditor = NSTextView()
    private let vocabularyStatus = NSTextField(wrappingLabelWithString: "")
    private var importButton: NSButton!
    private var modelButton: NSButton!
    private var micButton: NSButton!
    private var accessButton: NSButton!
    private let modelState = NSTextField(wrappingLabelWithString: "Checking…")
    private let micState = NSTextField(wrappingLabelWithString: "")
    private let accessState = NSTextField(wrappingLabelWithString: "")
    private let keyState = NSTextField(wrappingLabelWithString: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Defaults first: Setup checkboxes read them while the window is built.
        UserDefaults.standard.register(defaults: [Self.cleanupDefaultsKey: true, DictationArchive.enabledKey: false, Self.learnDefaultsKey: false,
                                                  ParakeetEngine.boostDefaultsKey: true])
        microphoneIndicator = MicrophoneIndicator()
        microphoneIndicator.preferredScreen = { [weak self] in
            guard let self, !self.isPreview, let center = self.insertion.targetCenter else { return nil }
            return MicrophoneIndicator.screen(containing: center)
        }
        buildWindow()
        buildMenu()
        dictation.keepsAudio = { UserDefaults.standard.bool(forKey: DictationArchive.enabledKey) }
        insertion.observeEdits = { UserDefaults.standard.bool(forKey: Self.learnDefaultsKey) }
        insertion.onEditsSettled = { [weak self] delivered, edited in self?.learn(delivered: delivered, edited: edited) }
        _ = try? archive.prune()
        reloadVocabulary()
        reloadCorrections()
        dictation.finisher.cleanup = { [weak self] in self?.cleanupConfig ?? TranscriptCleanup() }
        dictation.finisher.isEnabled = { UserDefaults.standard.bool(forKey: Self.cleanupDefaultsKey) }
        dictation.onChange = { [weak self] in self?.refresh() }
        dictation.onComplete = { [weak self] delivered in
            guard let self else { return }
            self.lastDelivery = delivered
            let result = self.isRetry ? "Recording recovered. Nothing was inserted; use Copy text." : self.isPreview ? "Preview ready. Copy it, or use Right Option from another app to insert directly." : self.insertion.insert(delivered.text)
            var pasteMs: Double?
            if !self.isRetry, let released = self.dictation.releasedAt {
                pasteMs = TranscriptFinisher.milliseconds(released.duration(to: .now))
                timingLog.log("release_to_paste_ms=\(pasteMs!, privacy: .public) preview=\(self.isPreview, privacy: .public)")
            }
            self.saveToArchive(delivered, outcome: result, pasteMs: pasteMs)
            self.notify(result, microphoneChanged: self.dictation.microphoneChanged)
        }
        dictation.willFinishEarly = { [weak self] in
            guard let self, !self.isPreview else { return }
            self.insertion.retargetToFocusedField()
        }
        insertion.onDelivery = { [weak self] result in
            if let released = self?.dictation.releasedAt {
                timingLog.log("release_to_delivery_check_ms=\(TranscriptFinisher.milliseconds(released.duration(to: .now)), privacy: .public) confirmed=\(result.hasPrefix("Inserted"), privacy: .public)")
            }
            if let self, let id = self.archiveID { try? self.archive.update(id) { $0.outcome = result } }
            self?.notify(result, microphoneChanged: self?.dictation.microphoneChanged == true)
        }
        keys.isActive = { [weak self] in self?.dictation.session.phase != .idle }
        keys.onStart = { [weak self] in self?.startDictation(preview: false) }
        keys.onStop = { [weak self] in self?.finishDictation() }
        keys.onCancel = { [weak self] in self?.keys.reset(); self?.dictation.cancel(reason: "shortcut (Escape or listener reset)") }
        keys.onDiscard = { [weak self] in
            // A single Right Option tap or an Option+key character: end the provisional recording without any message.
            guard let self else { return }
            self.quietIdle = true
            self.keys.reset()
            self.dictation.cancel(reason: "provisional (single tap or Option+key)")
        }
        keys.onHandsFree = { [weak self] in self?.handsFree = true; self?.refresh() }
        keys.onAvailabilityChange = { [weak self] available in
            guard let self else { return }
            eventLog.log("shortcut listener available=\(available, privacy: .public)")
            if !available && self.dictation.session.phase != .idle { self.keys.reset(); self.dictation.interrupt("Recording stopped because the shortcut became unavailable.") }
            self.refresh()
        }
        _ = keys.start()
        registerHotkey()
        let workspace: [(Notification.Name, @MainActor (AppDelegate) -> Void)] = [
            (NSWorkspace.willSleepNotification, { $0.suspendDictation(untilWake: true) }),
            (NSWorkspace.sessionDidResignActiveNotification, { $0.suspendDictation() }),
            (NSWorkspace.didWakeNotification, { $0.resumeDictation(afterWake: true) }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { $0.resumeDictation() })
        ]
        for (name, action) in workspace {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        // Locking the screen neither sleeps the Mac nor resigns the session, so it needs its own notices.
        // They must arrive at once: AppKit holds distributed notifications for an app that is not in front.
        let system = DistributedNotificationCenter.default()
        system.addObserver(self, selector: #selector(screenLocked), name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        system.addObserver(self, selector: #selector(screenUnlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil, suspensionBehavior: .deliverImmediately)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSetup() }
        })
        // System Settings posts this when the Accessibility list changes; trust updates shortly after.
        observers.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self?.refreshSetup() } }
        })
        // Launching must not take focus from the app you're writing in; show the window only when setup needs you.
        if !AXIsProcessTrusted() || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized || CommandLine.arguments.contains("--smoke-test") {
            showWindow()
        }
        dictation.refreshStatus()
        if CommandLine.arguments.contains("--smoke-test") {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { exit(1) }
                    print("UI visible: \(self.panel.isVisible); fallback shortcut: \(self.hotkeyStatus)")
                    print("Shortcut available: \(self.keys.isAvailable); Accessibility: \(AXIsProcessTrusted()); microphone: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
                    print("Indicator can take focus: \(self.microphoneIndicator.panel.canBecomeKey)")
                    print("No microphone capture or permission requests")
                    NSApp.terminate(nil)
                }
            }
        }
        if CommandLine.arguments.contains("--reopen-test") {
            panel.orderOut(nil)
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    let passed = self?.panel.isVisible == true && self?.panel.isKeyWindow == true
                    print("Reopen brings setup window forward: \(passed)")
                    exit(passed ? 0 : 1)
                }
            }
        }
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.toolTip = "LocalFlow · Hold Right Option to talk"
        let menu = NSMenu()
        toggleItem = NSMenuItem(title: "Start dictation", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        copyItem = NSMenuItem(title: "Copy last transcript", action: #selector(copyTranscript), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        retryItem = NSMenuItem(title: "Retry last recording", action: #selector(retryRecording), keyEquivalent: "")
        retryItem.target = self
        menu.addItem(retryItem)
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Open LocalFlow…", action: #selector(showWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit LocalFlow", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
    }

    private func label(_ text: String, size: CGFloat = 13, color: NSColor = .labelColor, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        return field
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func column(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func setupRow(_ title: String, detail: String, state: NSTextField, button actionButton: NSButton) -> NSView {
        state.font = .systemFont(ofSize: 12, weight: .medium)
        state.lineBreakMode = .byWordWrapping
        state.maximumNumberOfLines = 0
        let text = column([label(title, size: 14, weight: .semibold), label(detail, size: 12, color: .secondaryLabelColor), state], spacing: 4)
        let row = NSView()
        text.translatesAutoresizingMaskIntoConstraints = false
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(text)
        row.addSubview(actionButton)
        for field in text.arrangedSubviews { field.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor), text.topAnchor.constraint(equalTo: row.topAnchor), text.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            actionButton.leadingAnchor.constraint(equalTo: text.trailingAnchor, constant: 16), actionButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            actionButton.centerYAnchor.constraint(equalTo: row.centerYAnchor), actionButton.widthAnchor.constraint(equalToConstant: 104)
        ])
        return row
    }

    private func divider() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    private func scrollableSection(_ section: NSStackView, name: String) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.identifier = NSUserInterfaceItemIdentifier(name)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let document = SectionDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        section.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(section)
        for view in section.arrangedSubviews { view.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            section.leadingAnchor.constraint(equalTo: document.leadingAnchor), section.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            section.topAnchor.constraint(equalTo: document.topAnchor, constant: 4), section.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -12)
        ])
        return scroll
    }

    private func buildWindow() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        panel.title = "LocalFlow"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentMinSize = NSSize(width: 520, height: 480)
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.center()
        let glass = NSGlassEffectView()
        glass.identifier = NSUserInterfaceItemIdentifier("glassSurface")
        glass.style = .regular
        glass.cornerRadius = 14
        glass.tintColor = NSColor.black.withAlphaComponent(0.12)
        glass.contentView = NSView()
        panel.contentView = glass
        let content = glass.contentView!
        let icon = NSImageView()
        icon.identifier = NSUserInterfaceItemIdentifier("brandIcon")
        icon.image = Bundle.main.url(forResource: "LocalFlow", withExtension: "png").flatMap { NSImage(contentsOf: $0) } ?? NSImage(named: NSImage.applicationIconName)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel("LocalFlow")
        icon.widthAnchor.constraint(equalToConstant: 38).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 38).isActive = true
        readiness.font = .systemFont(ofSize: 12, weight: .medium)
        readiness.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = NSStackView(views: [icon, label("LocalFlow", size: 21, weight: .semibold), NSView(), readiness])
        header.spacing = 10
        header.alignment = .centerY
        tabs = NSSegmentedControl(labels: ["Dictation", "Vocabulary", "Setup"], trackingMode: .selectOne, target: self, action: #selector(changeSection))
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        tabs.segmentDistribution = .fillEqually

        let keycap = NSBox()
        keycap.boxType = .custom
        keycap.borderWidth = 1
        keycap.borderColor = NSColor.labelColor.withAlphaComponent(0.18)
        keycap.fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.78)
        keycap.cornerRadius = 11
        keycap.wantsLayer = true
        let keyShadow = NSShadow()
        keyShadow.shadowColor = NSColor.black.withAlphaComponent(0.36)
        keyShadow.shadowBlurRadius = 0
        keyShadow.shadowOffset = NSSize(width: 0, height: -3)
        keycap.shadow = keyShadow
        keycap.contentViewMargins = .zero
        keycap.widthAnchor.constraint(equalToConstant: 64).isActive = true
        keycap.heightAnchor.constraint(equalToConstant: 60).isActive = true
        let keyLabel = label("⌥", size: 26, weight: .medium)
        keyLabel.font = .monospacedSystemFont(ofSize: 26, weight: .medium)
        keyLabel.translatesAutoresizingMaskIntoConstraints = false
        keycap.addSubview(keyLabel)
        NSLayoutConstraint.activate([keyLabel.centerXAnchor.constraint(equalTo: keycap.centerXAnchor), keyLabel.centerYAnchor.constraint(equalTo: keycap.centerYAnchor)])
        let instruction = column([
            label("Hold to speak.", size: 18, weight: .semibold),
            label("Release to insert into your text box.", size: 13, color: .secondaryLabelColor),
            label("Hands-free: Right Option + Command · tap Right Option to finish · Esc cancels", size: 11, color: .secondaryLabelColor)
        ], spacing: 6)
        let shortcut = NSStackView(views: [keycap, instruction])
        shortcut.spacing = 16
        shortcut.alignment = .centerY
        destination.font = .systemFont(ofSize: 12)
        destination.textColor = .secondaryLabelColor
        destination.lineBreakMode = .byTruncatingTail
        status.identifier = NSUserInterfaceItemIdentifier("deliveryResult")
        status.font = .systemFont(ofSize: 15, weight: .semibold)
        status.textColor = .labelColor
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        editsSummary.identifier = NSUserInterfaceItemIdentifier("cleanupSummary")
        editsSummary.font = .systemFont(ofSize: 11)
        editsSummary.textColor = .secondaryLabelColor
        editsSummary.maximumNumberOfLines = 3
        let receipt = column([status, destination, editsSummary], spacing: 5)
        for view in receipt.arrangedSubviews { view.widthAnchor.constraint(equalTo: receipt.widthAnchor).isActive = true }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.font = .systemFont(ofSize: 16)
        transcript.textColor = .textColor
        transcript.drawsBackground = false
        transcriptParagraph.lineSpacing = 6
        transcript.defaultParagraphStyle = transcriptParagraph
        transcript.textContainerInset = NSSize(width: 18, height: 16)
        transcript.autoresizingMask = [.width]
        transcript.isVerticallyResizable = true
        transcript.textContainer?.widthTracksTextView = true
        transcript.setAccessibilityLabel("Last transcript")
        scroll.documentView = transcript
        emptyTranscript.font = .systemFont(ofSize: 14)
        emptyTranscript.textColor = .secondaryLabelColor
        let transcriptSurface = NSBox()
        transcriptSurface.identifier = NSUserInterfaceItemIdentifier("transcriptSurface")
        transcriptSurface.boxType = .custom
        transcriptSurface.borderWidth = 1
        transcriptSurface.borderColor = NSColor.labelColor.withAlphaComponent(0.12)
        transcriptSurface.fillColor = NSColor.textBackgroundColor.withAlphaComponent(0.94)
        transcriptSurface.cornerRadius = 9
        transcriptSurface.contentViewMargins = .zero
        let retention = label("Only the latest transcript is kept.", size: 11, color: .secondaryLabelColor)
        for view in [scroll, emptyTranscript, retention] {
            view.translatesAutoresizingMaskIntoConstraints = false
            transcriptSurface.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: transcriptSurface.leadingAnchor, constant: 2), scroll.trailingAnchor.constraint(equalTo: transcriptSurface.trailingAnchor, constant: -2),
            scroll.topAnchor.constraint(equalTo: transcriptSurface.topAnchor, constant: 2), scroll.bottomAnchor.constraint(equalTo: retention.topAnchor, constant: -8),
            emptyTranscript.leadingAnchor.constraint(equalTo: transcriptSurface.leadingAnchor, constant: 20), emptyTranscript.trailingAnchor.constraint(equalTo: transcriptSurface.trailingAnchor, constant: -20), emptyTranscript.topAnchor.constraint(equalTo: transcriptSurface.topAnchor, constant: 20),
            retention.leadingAnchor.constraint(equalTo: transcriptSurface.leadingAnchor, constant: 20), retention.trailingAnchor.constraint(equalTo: transcriptSurface.trailingAnchor, constant: -20), retention.bottomAnchor.constraint(equalTo: transcriptSurface.bottomAnchor, constant: -16),
            transcriptSurface.heightAnchor.constraint(equalToConstant: 226)
        ])
        toggleButton = button("Test microphone…", #selector(preview))
        toggleButton.identifier = NSUserInterfaceItemIdentifier("microphoneTest")
        toggleButton.toolTip = "Preview dictation here without inserting into another app."
        cancelButton = button("Cancel", #selector(cancel))
        copyButton = button("Copy text", #selector(copyTranscript))
        copyButton.identifier = NSUserInterfaceItemIdentifier("copyTranscript")
        copyButton.controlSize = .large
        copyButton.tintProminence = .primary
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageLeading
        copyButton.widthAnchor.constraint(equalToConstant: 126).isActive = true
        copyButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
        let privacyIcon = NSImageView(image: NSImage(systemSymbolName: "lock", accessibilityDescription: nil)!)
        privacyIcon.contentTintColor = .secondaryLabelColor
        privacyIcon.widthAnchor.constraint(equalToConstant: 12).isActive = true
        let privacy = NSStackView(views: [privacyIcon, label("Audio stays on this Mac", size: 11, color: .secondaryLabelColor)])
        privacy.spacing = 6
        privacy.alignment = .centerY
        copyOriginalButton = button("Copy original", #selector(copyOriginal))
        copyOriginalButton.identifier = NSUserInterfaceItemIdentifier("copyOriginal")
        copyOriginalButton.toolTip = "Copy the recognizer's words before cleanup."
        retryButton = button("Retry", #selector(retryRecording))
        retryButton.identifier = NSUserInterfaceItemIdentifier("retryRecording")
        retryButton.toolTip = "Transcribe the recording that did not finish. The words appear here."
        let fixButton = button("Add correction…", #selector(addCorrection))
        fixButton.identifier = NSUserInterfaceItemIdentifier("addCorrection")
        fixButton.toolTip = "Select misheard words in the transcript, then add what you meant."
        let recovery = NSStackView(views: [fixButton, copyOriginalButton, NSView(), retryButton, copyButton])
        recovery.spacing = 8
        recovery.alignment = .centerY
        let controls = NSStackView(views: [toggleButton, cancelButton, NSView(), privacy])
        controls.spacing = 8
        controls.alignment = .centerY
        let dictationView = column([shortcut, divider(), receipt, transcriptSurface, recovery, divider(), controls], spacing: 16)

        let vocabularyScroll = NSScrollView()
        vocabularyScroll.hasVerticalScroller = true
        vocabularyScroll.autohidesScrollers = true
        vocabularyScroll.borderType = .bezelBorder
        vocabularyEditor.font = .systemFont(ofSize: 14)
        vocabularyEditor.isRichText = false
        vocabularyEditor.isAutomaticSpellingCorrectionEnabled = false
        vocabularyEditor.isAutomaticTextReplacementEnabled = false
        vocabularyEditor.isAutomaticQuoteSubstitutionEnabled = false
        vocabularyEditor.textContainerInset = NSSize(width: 12, height: 12)
        vocabularyEditor.isVerticallyResizable = true
        vocabularyEditor.autoresizingMask = [.width]
        vocabularyEditor.textContainer?.widthTracksTextView = true
        vocabularyEditor.setAccessibilityLabel("Personal vocabulary, one word or phrase per line")
        vocabularyScroll.documentView = vocabularyEditor
        vocabularyScroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
        vocabularyStatus.font = .systemFont(ofSize: 12)
        vocabularyStatus.textColor = .secondaryLabelColor
        importButton = button("Import from notes…", #selector(importVocabulary))
        let vocabularyControls = NSStackView(views: [button("Save vocabulary", #selector(saveVocabulary)), importButton, button("Reload", #selector(reloadVocabulary))])
        vocabularyControls.spacing = 8
        let correctionsScroll = NSScrollView()
        correctionsScroll.hasVerticalScroller = true
        correctionsScroll.autohidesScrollers = true
        correctionsScroll.borderType = .bezelBorder
        for editor in [correctionsEditor] {
            editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            editor.isRichText = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.textContainerInset = NSSize(width: 12, height: 10)
            editor.isVerticallyResizable = true
            editor.autoresizingMask = [.width]
            editor.textContainer?.widthTracksTextView = true
        }
        correctionsEditor.setAccessibilityLabel("Corrections, one per line: heard -> written")
        correctionsScroll.documentView = correctionsEditor
        correctionsScroll.heightAnchor.constraint(equalToConstant: 120).isActive = true
        correctionsStatus.font = .systemFont(ofSize: 12)
        correctionsStatus.textColor = .secondaryLabelColor
        let correctionControls = NSStackView(views: [button("Save corrections", #selector(saveCorrections)), button("Undo last save", #selector(undoCorrections))])
        correctionControls.spacing = 8
        let vocabularyView = column([
            label("Your words, spelled your way.", size: 20, weight: .semibold),
            label("Names, projects, and phrases you use. One per line, up to 100. Saved words guide recognition from your next recording. File names such as Sources/App.swift also fix their spoken form (“sources slash app dot swift”).", size: 13, color: .secondaryLabelColor),
            vocabularyScroll, vocabularyControls, vocabularyStatus,
            label("Import reads local note titles and project names. Review the words, then save. Your notes are never uploaded.", size: 11, color: .secondaryLabelColor),
            divider(),
            label("Corrections", size: 15, weight: .semibold),
            label("When a word keeps coming out wrong, add what you see and what you meant: kuba -> Mukuba. Applied after recognition, whole phrases only. Single everyday words are refused so normal text is never rewritten.", size: 12, color: .secondaryLabelColor),
            correctionsScroll, correctionControls, correctionsStatus,
            suggestionsRow()
        ], spacing: 16)
        modelButton = button("Download…", #selector(downloadModel))
        micButton = button("Allow…", #selector(allowMicrophone))
        accessButton = button("Enable…", #selector(allowAccessibility))
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let versionLabel = label("LocalFlow \(version)" + (build.map { " · Build \($0)" } ?? ""), size: 11, color: .secondaryLabelColor)
        versionLabel.identifier = NSUserInterfaceItemIdentifier("appVersion")
        let setup = column([
            label("Ready when you are.", size: 20, weight: .semibold),
            label("Check access, then keep writing in your own app.", size: 13, color: .secondaryLabelColor),
            recognizerRow(),
            boostRow(),
            setupRow("Local speech model", detail: "The selected recognizer's model on this Mac.", state: modelState, button: modelButton),
            setupRow("Microphone", detail: "Records only when you start dictation.", state: micState, button: micButton),
            setupRow("Insert into your apps", detail: "Accessibility enables insertion and the Right Option shortcut.", state: accessState, button: accessButton),
            setupRow("Right Option key", detail: "Hold to talk. Press Right Option + Command together for hands-free; tap Right Option to finish. The Globe key stays yours for emoji.", state: keyState, button: button("Keyboard…", #selector(keyboardSettings))),
            cleanupToggleRow(),
            archiveRow(),
            button("Refresh setup", #selector(refreshSetup)),
            label("Backup shortcut: Control–Shift–D (toggles hands-free). Microphone testing works without Accessibility. No account or cloud transcription.", size: 11, color: .secondaryLabelColor),
            versionLabel
        ], spacing: 18)
        sections = [scrollableSection(dictationView, name: "dictationSection"), scrollableSection(vocabularyView, name: "vocabularySection"), scrollableSection(setup, name: "setupSection")]
        let sectionHolder = NSView()
        for section in sections {
            section.translatesAutoresizingMaskIntoConstraints = false
            sectionHolder.addSubview(section)
            NSLayoutConstraint.activate([
                section.leadingAnchor.constraint(equalTo: sectionHolder.leadingAnchor), section.trailingAnchor.constraint(equalTo: sectionHolder.trailingAnchor),
                section.topAnchor.constraint(equalTo: sectionHolder.topAnchor), section.bottomAnchor.constraint(equalTo: sectionHolder.bottomAnchor)
            ])
        }
        sections[1].isHidden = true
        sections[2].isHidden = true
        let stack = column([header, tabs, sectionHolder], spacing: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor), tabs.widthAnchor.constraint(equalTo: stack.widthAnchor), sectionHolder.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sectionHolder.heightAnchor.constraint(greaterThanOrEqualToConstant: 280)
        ])
    }

    @objc private func changeSection() {
        for (index, section) in sections.enumerated() { section.isHidden = index != tabs.selectedSegment }
    }

    @objc private func reloadVocabulary() {
        do {
            let terms = try PersonalVocabulary.load()
            vocabularyEditor.string = terms.joined(separator: "\n")
            vocabularyStatus.stringValue = "\(terms.count) saved terms · used from your next recording"
        } catch { vocabularyStatus.stringValue = error.localizedDescription }
        rebuildCleanup()
    }

    private func rebuildCleanup() {
        let rules = (try? CorrectionRules.load()) ?? []
        // What you corrected to is vocabulary too: near-misses of it are repaired like any saved name.
        var terms = (try? PersonalVocabulary.load()) ?? []
        for written in rules.map(\.written) where !terms.contains(where: { $0.caseInsensitiveCompare(written) == .orderedSame }) { terms.append(written) }
        cleanupConfig = TranscriptCleanup(rules: rules, terms: terms)
        let boost = UserDefaults.standard.bool(forKey: ParakeetEngine.boostDefaultsKey) ? terms : []
        Task { await ParakeetEngine.shared.setBoostTerms(boost) }
    }

    private func reloadCorrections() {
        do {
            let lines = try CorrectionRules.lines()
            correctionsEditor.string = lines.joined(separator: "\n")
            correctionsStatus.stringValue = "\(try CorrectionRules.load().count) corrections · applied from your next recording"
        } catch { correctionsStatus.stringValue = error.localizedDescription }
        rebuildCleanup()
    }

    @objc private func saveCorrections() {
        do {
            try CorrectionRules.save(correctionsEditor.string.components(separatedBy: .newlines))
            reloadCorrections()
        } catch { correctionsStatus.stringValue = error.localizedDescription }
    }

    @objc private func undoCorrections() {
        do {
            let undone = try CorrectionRules.undo()
            reloadCorrections()
            if !undone { correctionsStatus.stringValue = "Nothing to undo. Only the most recent save can be undone." }
        } catch { correctionsStatus.stringValue = error.localizedDescription }
    }

    // MARK: Evaluation archive and learning from edits (both opt-in)

    private func boostRow() -> NSView {
        boostToggle = NSButton(checkboxWithTitle: "Boost my names and terms in Parakeet", target: self, action: #selector(toggleBoost))
        boostToggle.identifier = NSUserInterfaceItemIdentifier("boostToggle")
        boostToggle.state = UserDefaults.standard.bool(forKey: ParakeetEngine.boostDefaultsKey) ? .on : .off
        boostDownload = button("Download booster…", #selector(downloadBooster))
        boostDownload.isHidden = ParakeetEngine.isBoosterInstalled || !ParakeetEngine.isAvailable
        return column([boostToggle,
                       label("Listens for your vocabulary and corrected names with a second small on-device model (Parakeet CTC 110M, about 100 MB). Only close matches to a name are replaced; everyday words never are.", size: 11, color: .secondaryLabelColor),
                       boostDownload], spacing: 6)
    }

    @objc private func toggleBoost() {
        UserDefaults.standard.set(boostToggle.state == .on, forKey: ParakeetEngine.boostDefaultsKey)
        rebuildCleanup()
    }

    @objc private func downloadBooster() {
        let alert = NSAlert()
        alert.messageText = "Download the name booster?"
        alert.informativeText = "LocalFlow will download Parakeet CTC 110M (about 100 MB) from Hugging Face into Application Support/FluidAudio. It runs on this Mac and works offline afterwards."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        boostDownload.isEnabled = false
        notify("Downloading the name booster…")
        Task {
            do {
                try await ParakeetEngine.downloadBooster()
                boostDownload.isHidden = ParakeetEngine.isBoosterInstalled
                rebuildCleanup()
                notify("Name booster ready.")
            } catch { notify("Booster download failed: \(error.localizedDescription)") }
            boostDownload.isEnabled = true
        }
    }

    private func saveToArchive(_ delivered: DeliveredTranscript, outcome: String, pasteMs: Double?) {
        archiveID = nil
        // A kept recording is promised to stay in memory.
        guard !isRetry, UserDefaults.standard.bool(forKey: DictationArchive.enabledKey), let audio = dictation.lastAudio, !audio.isEmpty else { return }
        let id = DictationArchive.makeID()
        let entry = DictationArchive.Entry(id: id, created: Date(), split: DictationArchive.split(for: id), duration: Double(audio.count) / 16_000,
                                           recognizer: RecognizerChoice.current.rawValue, cleanupVersion: TranscriptCleanup.version,
                                           app: isPreview ? "Preview" : insertion.targetName, raw: delivered.raw, delivered: delivered.text,
                                           edits: delivered.edits.map(\.description), recognitionMs: dictation.lastRecognitionMs,
                                           releaseToPasteMs: pasteMs, outcome: outcome, edited: nil)
        do {
            try archive.save(entry, samples: audio)
            archiveID = id
        } catch { archiveStatus.stringValue = "Could not save the dictation: \(error.localizedDescription)" }
        refreshArchiveStatus()
    }

    private func learn(delivered: String, edited: String) {
        guard UserDefaults.standard.bool(forKey: Self.learnDefaultsKey) else { return }
        if let id = archiveID { try? archive.update(id) { $0.edited = edited } }
        let found = CorrectionSuggestions.derive(delivered: delivered, edited: edited)
        guard !found.isEmpty else { return }
        try? CorrectionSuggestions.record(found, existing: (try? CorrectionRules.load()) ?? [])
        refreshSuggestions()
    }

    private func archiveRow() -> NSView {
        archiveToggle = NSButton(checkboxWithTitle: "Keep dictations on this Mac to measure and improve LocalFlow", target: self, action: #selector(toggleArchive))
        archiveToggle.identifier = NSUserInterfaceItemIdentifier("archiveToggle")
        archiveToggle.state = UserDefaults.standard.bool(forKey: DictationArchive.enabledKey) ? .on : .off
        learnToggle = NSButton(checkboxWithTitle: "Learn from my fixes: suggest corrections when I edit inserted text", target: self, action: #selector(toggleLearning))
        learnToggle.identifier = NSUserInterfaceItemIdentifier("learnToggle")
        learnToggle.state = UserDefaults.standard.bool(forKey: Self.learnDefaultsKey) ? .on : .off
        archiveStatus.font = .systemFont(ofSize: 11)
        archiveStatus.textColor = .secondaryLabelColor
        let deleteButton = button("Delete kept dictations", #selector(deleteArchive))
        refreshArchiveStatus()
        return column([archiveToggle,
                       label("Saves each finished dictation's audio and text in Application Support/LocalFlow/Evaluation (owner-only). Each one is deleted once a review round has used it, after 30 days unreviewed, or oldest-first above 500 MB.", size: 11, color: .secondaryLabelColor),
                       archiveStatus, deleteButton, learnToggle,
                       label("After a confirmed insertion, LocalFlow re-reads only the inserted text in that field for up to 90 seconds. Name fixes become suggestions in Vocabulary; nothing changes until you save them.", size: 11, color: .secondaryLabelColor)], spacing: 6)
    }

    private func refreshArchiveStatus() {
        let usage = archive.usage()
        archiveStatus.stringValue = usage.count == 0 ? "No dictations kept." :
            "\(usage.count) kept · \(ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)) · \(usage.unreviewedHoldout) held out for the next review" +
            (usage.unreviewedHoldout >= 25 ? ": a review round is due" : "")
    }

    @objc private func toggleArchive() {
        if archiveToggle.state == .on {
            let alert = NSAlert()
            alert.messageText = "Keep dictations for evaluation?"
            alert.informativeText = "LocalFlow will save the audio and text of each finished dictation on this Mac only. Cancelled dictations are never kept. You can delete them at any time."
            alert.addButton(withTitle: "Keep dictations")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { archiveToggle.state = .off; return }
        }
        UserDefaults.standard.set(archiveToggle.state == .on, forKey: DictationArchive.enabledKey)
        refreshArchiveStatus()
    }

    @objc private func toggleLearning() {
        if learnToggle.state == .on {
            let alert = NSAlert()
            alert.messageText = "Learn from your fixes?"
            alert.informativeText = "After each confirmed insertion, LocalFlow will re-read only the inserted text in that field every second for up to 90 seconds, and turn small name fixes into suggestions you review. Nothing is applied automatically."
            alert.addButton(withTitle: "Learn from fixes")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { learnToggle.state = .off; return }
        }
        UserDefaults.standard.set(learnToggle.state == .on, forKey: Self.learnDefaultsKey)
        if learnToggle.state == .off { insertion.finishObservingEdits() }
    }

    @objc private func deleteArchive() {
        do { try archive.deleteAll(); archiveID = nil } catch { archiveStatus.stringValue = error.localizedDescription; return }
        refreshArchiveStatus()
    }

    private func suggestionsRow() -> NSView {
        suggestionsStatus.font = .systemFont(ofSize: 12)
        suggestionsStatus.textColor = .secondaryLabelColor
        suggestionsButtons = NSStackView(views: [button("Review suggestions", #selector(reviewSuggestions)), button("Dismiss", #selector(dismissSuggestions))])
        suggestionsButtons.spacing = 8
        refreshSuggestions()
        return column([suggestionsStatus, suggestionsButtons], spacing: 8)
    }

    private func refreshSuggestions() {
        let suggestions = CorrectionSuggestions.load()
        suggestionsButtons?.isHidden = suggestions.isEmpty
        suggestionsStatus.stringValue = suggestions.isEmpty ? "" : "Suggested from your fixes: " +
            suggestions.prefix(4).map { "\($0.rule.heard) → \($0.rule.written)" + ($0.count > 1 ? " ×\($0.count)" : "") }.joined(separator: " · ") +
            (suggestions.count > 4 ? " · +\(suggestions.count - 4) more" : "")
    }

    /// Moves suggestions into the corrections editor for review; they apply only after Save corrections.
    @objc private func reviewSuggestions() {
        let lines = CorrectionSuggestions.load().map(\.rule.line)
        guard !lines.isEmpty else { return }
        let existing = correctionsEditor.string.trimmingCharacters(in: .newlines)
        correctionsEditor.string = ([existing].filter { !$0.isEmpty } + lines).joined(separator: "\n")
        try? CorrectionSuggestions.save([])
        refreshSuggestions()
        correctionsStatus.stringValue = "Suggestions added below your corrections. Edit or delete any line, then Save corrections."
    }

    @objc private func dismissSuggestions() {
        try? CorrectionSuggestions.save([])
        refreshSuggestions()
    }

    private func cleanupToggleRow() -> NSView {
        cleanupToggle = NSButton(checkboxWithTitle: "Clean up transcripts before inserting", target: self, action: #selector(toggleCleanup))
        cleanupToggle.identifier = NSUserInterfaceItemIdentifier("cleanupToggle")
        cleanupToggle.state = UserDefaults.standard.bool(forKey: Self.cleanupDefaultsKey) ? .on : .off
        return column([cleanupToggle, label("Removes um/uh and stutters, resolves clear spoken corrections (“Tuesday, sorry, Wednesday”), applies your corrections and file names, and formats spoken lists. Your original words stay available with Copy original.", size: 11, color: .secondaryLabelColor)], spacing: 4)
    }

    @objc private func toggleCleanup() {
        UserDefaults.standard.set(cleanupToggle.state == .on, forKey: Self.cleanupDefaultsKey)
    }

    @objc private func addCorrection() {
        let selected = (transcript.string as NSString).substring(with: transcript.selectedRange()).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !selected.isEmpty, !selected.contains("\n") else {
            notify("Select the misheard words in the transcript, then choose Add correction.")
            return
        }
        let existing = correctionsEditor.string.trimmingCharacters(in: .newlines)
        correctionsEditor.string = (existing.isEmpty ? "" : existing + "\n") + "\(selected) -> "
        tabs.selectedSegment = 1
        changeSection()
        panel.makeFirstResponder(correctionsEditor)
        correctionsEditor.setSelectedRange(NSRange(location: (correctionsEditor.string as NSString).length, length: 0))
        correctionsStatus.stringValue = "Type what you meant after the arrow, then Save corrections."
    }

    @objc private func copyOriginal() {
        guard let raw = lastDelivery?.raw else { return }
        insertion.restoreClipboardNow()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(raw, forType: .string)
        notify("Copied. Paste your words wherever you want.")
    }

    @objc private func saveVocabulary() {
        do {
            let terms = try PersonalVocabulary.normalized(vocabularyEditor.string.components(separatedBy: .newlines))
            try PersonalVocabulary.save(terms)
            dictation.vocabularyDidChange()
            reloadVocabulary()
        } catch { vocabularyStatus.stringValue = error.localizedDescription }
    }

    @objc private func importVocabulary() {
        importButton.isEnabled = false
        vocabularyStatus.stringValue = "Reading local note titles…"
        Task {
            defer { importButton.isEnabled = true }
            do {
                let candidates = try await Task.detached(priority: .userInitiated) { try PersonalVocabulary.importCandidates() }.value
                let merged = try PersonalVocabulary.normalized(vocabularyEditor.string.components(separatedBy: .newlines) + candidates)
                vocabularyEditor.string = merged.joined(separator: "\n")
                vocabularyStatus.stringValue = "\(merged.count) terms ready to review. Save to use them."
            } catch { vocabularyStatus.stringValue = error.localizedDescription }
        }
    }

    private func registerHotkey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, pointer -> OSStatus in
            guard let pointer else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<AppDelegate>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { owner.toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { hotkeyStatus = installed; return }
        hotkeyStatus = RegisterEventHotKey(DictationShortcut.keyCode, DictationShortcut.modifiers, EventHotKeyID(signature: 0x4C464C57, id: 1), GetApplicationEventTarget(), 0, &hotkey)
    }

    private func refresh() {
        let phase = dictation.session.phase
        let targetLabel = isPreview ? "Preview" : insertion.targetName
        // Hands-free recordings say how to finish, since no key is being held.
        let detail = handsFree && phase == .recording ? [targetLabel, "tap ⌥ to finish"].compactMap { $0 }.joined(separator: " · ") : targetLabel
        microphoneIndicator.update(isOn: dictation.microphoneIsOn, phase: phase, target: detail)
        if phase == .idle && previousPhase != .idle {
            keys.reset()
            if quietIdle {
                quietIdle = false
            } else {
                lastResultMessage = dictation.message
                microphoneIndicator.showFeedback(dictation.message, target: isPreview ? "Preview" : insertion.targetName, microphoneChanged: dictation.microphoneChanged)
            }
        }
        previousPhase = phase
        if !dictation.session.text.isEmpty { recoveredText = dictation.session.text }
        // After a delivery, recovery shows what was pasted; Copy original keeps the recognizer's words.
        if phase == .idle, let lastDelivery, lastDelivery.raw == recoveredText { recoveredText = lastDelivery.text }
        transcript.string = dictation.session.phase == .idle ? recoveredText : dictation.session.text
        let delivered = phase == .idle ? lastDelivery : nil
        copyOriginalButton.isHidden = delivered?.cleaned != true
        editsSummary.isHidden = delivered == nil || (delivered!.edits.isEmpty && delivered!.modelNote == nil)
        if let delivered { editsSummary.stringValue = Self.summary(delivered) }
        transcript.textStorage?.addAttribute(.paragraphStyle, value: transcriptParagraph, range: NSRange(location: 0, length: (transcript.string as NSString).length))
        emptyTranscript.isHidden = !transcript.string.isEmpty
        toggleButton.title = phase == .recording ? "Finish dictation" : phase == .finishing ? "Finishing…" : "Test microphone…"
        toggleButton.isEnabled = phase != .finishing
        toggleItem.title = phase == .idle ? "Start dictation  ⌃⇧D" : "Finish dictation  ⌃⇧D"
        toggleItem.isEnabled = phase != .finishing
        cancelButton.isEnabled = phase != .idle
        cancelButton.isHidden = phase == .idle
        copyButton.isEnabled = !recoveredText.isEmpty
        copyButton.bezelColor = copyButton.isEnabled ? accentColor : .controlColor
        let copyInk: NSColor = copyButton.isEnabled ? .black : .disabledControlTextColor
        copyButton.contentTintColor = copyInk
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [copyInk]))
        copyButton.image?.isTemplate = false
        copyButton.attributedTitle = NSAttributedString(string: "Copy text", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: copyButton.isEnabled ? NSColor.black : NSColor.disabledControlTextColor
        ])
        copyItem.isEnabled = copyButton.isEnabled
        retryButton.isHidden = !dictation.canRetry
        retryButton.isEnabled = phase == .idle
        retryItem.isHidden = !dictation.canRetry
        retryItem.isEnabled = phase == .idle
        statusItem.button?.image = NSImage(systemSymbolName: dictation.microphoneIsOn ? "mic.fill" : "waveform", accessibilityDescription: dictation.microphoneIsOn ? "LocalFlow microphone on" : "LocalFlow microphone off")
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let access = AXIsProcessTrusted()
        let ready = mic && access && dictation.modelIsReady && keys.isAvailable
        let routineSetup = dictation.message.hasPrefix("Local model: ") || dictation.message == "Click Set up to prepare local dictation."
        let emptyReady = phase == .idle && lastResultMessage == nil && routineSetup
        status.stringValue = emptyReady ? (ready ? "Last dictation" : "Finish setup to dictate") : (phase == .idle ? lastResultMessage ?? dictation.message : dictation.message)
        status.font = .systemFont(ofSize: emptyReady ? 12 : 15, weight: emptyReady ? .medium : .semibold)
        status.textColor = emptyReady ? .secondaryLabelColor : .labelColor
        destination.isHidden = emptyReady
        let emptyCopy = NSMutableAttributedString(string: "Your words will appear here.", attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor.labelColor])
        emptyCopy.append(NSAttributedString(string: "\n\n" + (ready ? "Hold Right Option in the app you’re writing in." : "Open Setup to prepare local dictation.") + "\nThis is your recovery copy.", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        emptyTranscript.attributedStringValue = emptyCopy
        readiness.stringValue = phase == .recording ? (dictation.microphoneIsOn ? "● Listening" : "Preparing…") : phase == .finishing ? "Finishing…" : ready ? "● Ready" : "Setup needed"
        readiness.textColor = dictation.microphoneIsOn ? .systemRed : (phase == .idle && ready ? accentColor : .secondaryLabelColor)
        modelState.stringValue = dictation.modelStatusMessage
        modelButton.title = dictation.modelIsReady ? "Ready" : "Download…"
        modelButton.isEnabled = !dictation.modelIsReady && phase == .idle
        micButton.title = mic ? "Settings…" : "Allow…"
        accessButton.title = access ? "Settings…" : "Enable…"
        micState.stringValue = mic ? "Allowed" : "Permission needed"
        accessState.stringValue = access ? "Allowed" : "Not allowed for this build. If LocalFlow is already switched on in Accessibility, select it, click −, then add /Applications/LocalFlow.app again."
        keyState.stringValue = keys.isAvailable ? "Right Option shortcut ready" : "Shortcut unavailable · enable Accessibility and refresh"
        if hotkeyStatus != noErr { keyState.stringValue += " · backup shortcut unavailable (\(hotkeyStatus))" }
        for field in [modelState, micState, accessState, keyState] { field.textColor = .secondaryLabelColor }
        if (phase != .idle || lastResultMessage != nil) && isPreview {
            destination.stringValue = isRetry ? "Kept recording · text stays in LocalFlow" : "Microphone test · text stays in LocalFlow"
        } else if (phase != .idle || lastResultMessage != nil), let target = insertion.targetName {
            destination.stringValue = "Destination · \(target)"
        } else {
            destination.stringValue = "Click a text field in any app, then hold Right Option."
        }
    }

    static func summary(_ delivered: DeliveredTranscript) -> String {
        let names: [CleanupEdit.Kind: String] = [.rule: "correction", .term: "file or term spelling", .command: "spoken command", .filler: "filler",
                                                 .repetition: "repeated word", .repair: "spoken correction", .list: "list", .paragraph: "paragraph break"]
        var counts: [(String, Int)] = []
        for edit in delivered.edits {
            let name = names[edit.kind]!
            if let index = counts.firstIndex(where: { $0.0 == name }) { counts[index].1 += 1 } else { counts.append((name, 1)) }
        }
        let parts = counts.map { $0.1 == 1 ? "1 \($0.0)" : "\($0.1) \($0.0)s" }
        var text = parts.isEmpty ? "" : "Cleaned up: " + parts.joined(separator: ", ") + "."
        let repairs = delivered.edits.filter { $0.kind == .repair || $0.kind == .rule }.prefix(2).map { "“\($0.before.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)))” → “\($0.after)”" }
        if !repairs.isEmpty { text += " " + repairs.joined(separator: " · ") }
        if let note = delivered.modelNote { text += (text.isEmpty ? "" : " ") + note }
        return text
    }

    /// Finishing follows the field you are in now, then hands off to recognition.
    private func finishDictation() {
        if dictation.session.phase == .recording && !isPreview { insertion.retargetToFocusedField() }
        dictation.stop()
    }

    @objc func toggle() {
        if dictation.session.phase == .recording { finishDictation(); return }
        startDictation(preview: false)
        // The menu item and Control–Shift–D are toggles, so the recording is hands-free.
        if dictation.session.phase != .idle { handsFree = true; refresh() }
    }

    private func startDictation(preview: Bool) {
        guard dictation.session.phase == .idle else { return }
        guard !insertion.busy else { notify("The previous paste is finishing. Try again in a moment."); return }
        isPreview = preview
        isRetry = false
        handsFree = false
        if !preview && !insertion.capture() { notify(insertion.captureMessage); return }
        lastResultMessage = nil
        lastDelivery = nil
        if !preview { panel.orderOut(nil) }
        dictation.start()
        if dictation.session.phase == .idle { notify(dictation.message) }
    }

    @objc private func retryRecording() {
        guard dictation.canRetry, dictation.session.phase == .idle else { return }
        guard !insertion.busy else { notify("The previous paste is finishing. Try again in a moment."); return }
        insertion.finishObservingEdits()
        isPreview = true
        isRetry = true
        handsFree = false
        lastResultMessage = nil
        lastDelivery = nil
        showWindow()
        dictation.retry()
        if dictation.session.phase == .idle { notify(dictation.message) }
    }

    @objc private func screenLocked() { suspendDictation() }

    @objc private func screenUnlocked() {
        guard !resumeDictation() else { return }
        // In case the notice arrives before macOS clears its lock flag.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { [weak self] in _ = self?.resumeDictation() } }
    }

    private func suspendDictation(untilWake: Bool = false) {
        let interrupted = dictation.session.phase != .idle
        keys.reset()
        dictation.suspend(untilWake: untilWake)
        if interrupted && dictation.message.hasSuffix(keptRecordingNote) { keptWhileAway = dictation.message }
    }

    @discardableResult
    private func resumeDictation(afterWake: Bool = false) -> Bool {
        guard dictation.resume(afterWake: afterWake) else { return false }
        if let message = keptWhileAway, dictation.canRetry, dictation.session.phase == .idle { notify(message) }
        keptWhileAway = nil
        return true
    }

    private func notify(_ message: String, microphoneChanged: Bool = false) {
        eventLog.log("status: \(message, privacy: .public)")
        lastResultMessage = message
        dictation.show(message)
        microphoneIndicator.showFeedback(message, target: isPreview ? "Preview" : insertion.targetName, microphoneChanged: microphoneChanged)
    }

    @objc private func preview() {
        if dictation.session.phase == .recording { dictation.stop(); return }
        startDictation(preview: true)
    }

    @objc private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        refresh()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    @objc private func cancel() { keys.reset(); dictation.cancel(reason: "Cancel button or window closed") }
    @objc private func refreshSetup() { _ = keys.start(); dictation.refreshStatus(); refresh() }

    @objc private func copyTranscript() {
        insertion.restoreClipboardNow()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(recoveredText, forType: .string)
        notify("Copied. Paste your words wherever you want.")
    }

    private func recognizerRow() -> NSView {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.identifier = NSUserInterfaceItemIdentifier("recognizerPicker")
        for choice in RecognizerChoice.allCases where choice == .apple || ParakeetEngine.isAvailable {
            picker.addItem(withTitle: choice.title)
            picker.lastItem?.representedObject = choice.rawValue
        }
        picker.selectItem(withTitle: RecognizerChoice.current.title)
        picker.target = self
        picker.action = #selector(changeRecognizer(_:))
        return column([label("Recognizer", size: 14, weight: .semibold), picker,
                       label("Parakeet transcribes once you release; Apple Dictation streams and uses your vocabulary as recognition hints. Both run on device; corrections and file names apply to either.", size: 11, color: .secondaryLabelColor)], spacing: 6)
    }

    @objc private func changeRecognizer(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, dictation.session.phase == .idle else {
            sender.selectItem(withTitle: RecognizerChoice.current.title)
            return
        }
        UserDefaults.standard.set(raw, forKey: RecognizerChoice.defaultsKey)
        dictation.recognizerDidChange()
        refresh()
    }

    @objc private func downloadModel() {
        if RecognizerChoice.current == .parakeet {
            let alert = NSAlert()
            alert.messageText = "Download the Parakeet speech model?"
            alert.informativeText = "LocalFlow will download Parakeet TDT 0.6B v2 (about 450 MB) from Hugging Face into Application Support/FluidAudio. This uses your internet connection once; transcription stays on your Mac and works offline afterwards."
            alert.addButton(withTitle: "Download Parakeet")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                lastResultMessage = nil
                dictation.downloadParakeet()
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Download Apple’s local speech model?"
        alert.informativeText = "macOS will download US-English speech assets. Allow several GB of free disk space. This uses your internet connection; transcription stays on your Mac."
        alert.addButton(withTitle: "Download model")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            lastResultMessage = nil
            dictation.downloadModel()
        }
    }

    @objc private func allowMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in Task { @MainActor in self?.refreshSetup() } }
        case .authorized: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        default: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }

    @objc private func allowAccessibility() {
        if AXIsProcessTrusted() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            return
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
        notify(trusted ? "Accessibility is allowed." : "Enable LocalFlow in Privacy & Security → Accessibility. If an older entry is enabled, remove it and add the current Applications copy.")
        refreshSetup()
    }

    @objc private func keyboardSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!) }
    @objc private func quit() { NSApp.terminate(nil) }

    func windowWillClose(_ notification: Notification) {
        if isPreview && dictation.session.phase != .idle { cancel() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        keys.stop()
        dictation.suspend()
        microphoneIndicator.panel.orderOut(nil)
        insertion.restoreClipboardNow()
        DistributedNotificationCenter.default().removeObserver(self)
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }
}

@main
enum LocalFlowMain {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--diagnostics") {
            Task {
                print("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
                print("DictationTranscriber US English supported: \(await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) != nil)")
                print("Installed dictation locales: \(await DictationTranscriber.installedLocales.map(\.identifier))")
                print("Personal vocabulary terms: \((try? PersonalVocabulary.load().count) ?? 0)")
                print("Microphone authorization (0 undetermined, 1 restricted, 2 denied, 3 authorized): \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
                print("Accessibility trusted: \(AXIsProcessTrusted())")
                print("No permissions requested, microphone opened, or assets downloaded.")
                exit(0)
            }
            dispatchMain()
        }
        if let index = CommandLine.arguments.firstIndex(of: "--replay"), index + 1 < CommandLine.arguments.count {
            // Microphone-free check of the shipped recognizer + cleanup path on audio files.
            let files = CommandLine.arguments[(index + 1)...].filter { !$0.hasPrefix("--") }
            Task {
                do {
                    let cleanup = TranscriptCleanup(rules: (try? CorrectionRules.load()) ?? [], terms: (try? PersonalVocabulary.load()) ?? [])
                    let finisher = TranscriptFinisher(cleanup: { cleanup })
                    let loadStart = ContinuousClock.now
                    await ParakeetEngine.shared.prepare()
                    if UserDefaults.standard.bool(forKey: ParakeetEngine.boostDefaultsKey) || UserDefaults.standard.object(forKey: ParakeetEngine.boostDefaultsKey) == nil {
                        await ParakeetEngine.shared.setBoostTerms((try? PersonalVocabulary.load()) ?? [])
                    }
                    print("parakeet installed=\(ParakeetEngine.isInstalled) load_ms=\(Int(TranscriptFinisher.milliseconds(loadStart.duration(to: .now))))")
                    for file in files {
                        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: file))
                        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
                        let source = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
                        try audio.read(into: source)
                        let conversion = try AudioConversion(from: audio.processingFormat, to: format)
                        let converted = try conversion.convert(source)
                        var samples = Array(UnsafeBufferPointer(start: converted.floatChannelData![0], count: Int(converted.frameLength)))
                        let tail = try conversion.flush()
                        samples += UnsafeBufferPointer(start: tail.floatChannelData![0], count: Int(tail.frameLength))
                        let start = ContinuousClock.now
                        let raw = try await ParakeetEngine.shared.transcribe(samples)
                        let recognized = ContinuousClock.now
                        let delivered = await finisher.finish(raw, isCurrent: { true })
                        print(String(format: "%@ audio_s=%.1f recognition_ms=%.0f cleanup_ms=%.1f edits=%d", URL(fileURLWithPath: file).lastPathComponent,
                                     Double(samples.count) / 16_000, TranscriptFinisher.milliseconds(start.duration(to: recognized)),
                                     TranscriptFinisher.milliseconds(recognized.duration(to: .now)), delivered?.edits.count ?? 0))
                        if CommandLine.arguments.contains("--print-text") { print("  " + (delivered?.text ?? "")) }
                    }
                    exit(0)
                } catch {
                    fputs("replay failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
            dispatchMain()
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
