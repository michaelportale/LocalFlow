import AppKit

final class IndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class MicrophoneIndicator {
    let panel: NSPanel
    let statusLabel = NSTextField(labelWithString: "Mic off")
    private let detailLabel = NSTextField(labelWithString: "")
    private let statusIcon = NSImageView()
    private var state: MicrophoneIndicatorState = .off
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var feedbackTimer: Timer?
    private var feedbackGeneration: UInt64 = 0
    /// The screen the user is dictating on (the destination field's screen); nil falls back to the pointer's screen.
    var preferredScreen: () -> NSScreen? = { nil }

    init() {
        panel = IndicatorPanel(contentRect: NSRect(x: 0, y: 0, width: 250, height: 56),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setAccessibilityLabel("LocalFlow microphone status")
        let surface = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 250, height: 56))
        surface.style = .regular
        surface.appearance = NSAppearance(named: .darkAqua)
        surface.cornerRadius = 18
        let content = NSView(frame: surface.bounds)
        surface.contentView = content
        panel.contentView = surface
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true
        statusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        statusLabel.textColor = .labelColor
        statusLabel.maximumNumberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [statusLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        // The text column fills the pill, so a short destination can never squeeze the status title ("Lis…").
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [statusIcon, stack])
        row.spacing = 10
        row.alignment = .centerY
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.trailingAnchor.constraint(equalTo: row.trailingAnchor)
        ])
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.position() } }
        // Entering or leaving a full-screen app changes the Space; keep a visible pill in front there.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.position()
                self.panel.orderFrontRegardless()
            }
        }
    }

    func update(isOn: Bool, phase: DictationSession.Phase, target: String? = nil) {
        let next = MicrophoneIndicatorState.resolve(isOn: isOn, phase: phase)
        state = next
        if next.isVisible { clearFeedback() }
        if !next.isVisible && feedbackTimer != nil { return }
        statusLabel.stringValue = next.title
        detailLabel.stringValue = next.detail(target: target)
        panel.setAccessibilityValue("\(next.title). \(next.detail(target: target))")
        guard next.isVisible else {
            panel.orderOut(nil)
            return
        }
        setIcon(next == .on ? "circle.fill" : "ellipsis.circle", color: next == .on ? .systemRed : .secondaryLabelColor)
        position()
        panel.orderFrontRegardless()
    }

    func showFeedback(_ message: String, target: String? = nil, microphoneChanged: Bool = false) {
        guard state == .off else { return }
        clearFeedback()
        let feedback = IndicatorFeedback.resolve(message, target: target, microphoneChanged: microphoneChanged)
        statusLabel.stringValue = feedback.title
        detailLabel.stringValue = feedback.detail
        switch feedback.kind {
        case .success: setIcon("checkmark.circle.fill", color: .systemGreen)
        case .pending: setIcon("ellipsis.circle", color: .secondaryLabelColor)
        case .unconfirmed: setIcon("questionmark.circle", color: .systemOrange)
        case .notice: setIcon("info.circle", color: .secondaryLabelColor)
        case .failure: setIcon("exclamationmark.circle.fill", color: .systemOrange)
        }
        panel.setAccessibilityValue("Mic off. \(message)\(target.map { " Destination: \($0)." } ?? "")")
        position()
        panel.orderFrontRegardless()
        let generation = feedbackGeneration
        let timer = Timer(timeInterval: feedback.duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.feedbackGeneration == generation, self.state == .off else { return }
                self.feedbackTimer = nil
                self.panel.orderOut(nil)
            }
        }
        feedbackTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func clearFeedback() {
        feedbackGeneration &+= 1
        feedbackTimer?.invalidate()
        feedbackTimer = nil
    }

    private func setIcon(_ symbol: String, color: NSColor) {
        statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        statusIcon.contentTintColor = color
    }

    static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    private func position() {
        guard let screen = preferredScreen() ?? Self.screen(containing: NSEvent.mouseLocation) ?? NSScreen.main else { return }
        // Under the notch on a notched display; otherwise just below the top edge (the menu bar hides in full screen).
        let top = screen.safeAreaInsets.top > 0 ? screen.frame.maxY - screen.safeAreaInsets.top : screen.frame.maxY - (NSStatusBar.system.thickness + 2)
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - panel.frame.width / 2, y: top - panel.frame.height - 5))
    }

    deinit {
        feedbackTimer?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }
}
