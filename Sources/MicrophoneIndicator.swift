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
    private var feedbackTimer: Timer?
    private var feedbackGeneration: UInt64 = 0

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
        let row = NSStackView(views: [statusIcon, stack])
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.position() } }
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

    func showFeedback(_ message: String, target: String? = nil) {
        guard state == .off else { return }
        clearFeedback()
        let feedback = IndicatorFeedback.resolve(message, target: target)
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

    private func position() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - panel.frame.width / 2,
                                     y: screen.frame.maxY - screen.safeAreaInsets.top - panel.frame.height - 5))
    }

    deinit {
        feedbackTimer?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }
}
