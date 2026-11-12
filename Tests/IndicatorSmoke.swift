import AppKit

// Render every visual state invisibly; this never captures microphone audio.
MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    let indicator = MicrophoneIndicator()
    indicator.panel.alphaValue = 0
    precondition(!indicator.panel.canBecomeKey && !indicator.panel.canBecomeMain && indicator.panel.ignoresMouseEvents)
    let cases: [(String, Bool, DictationSession.Phase, String)] = [
        ("off", false, .idle, "Mic off"),
        ("preparing", false, .recording, "Starting"),
        ("on", true, .recording, "Listening"),
        ("finishing", false, .finishing, "Finishing")
    ]
    // A short destination must not squeeze the title ("Lis…"): the title gets the pill's full text width.
    for target in ["Devin", "Codex · tap ⌥ to finish"] {
        indicator.update(isOn: true, phase: .recording, target: target)
        indicator.panel.contentView!.layoutSubtreeIfNeeded()
        precondition(indicator.statusLabel.frame.width >= indicator.statusLabel.intrinsicContentSize.width && indicator.statusLabel.frame.width > 150,
                     "The status title is never truncated by a short destination (\(target))")
    }
    for (name, isOn, phase, label) in cases {
        indicator.update(isOn: isOn, phase: phase)
        precondition(indicator.statusLabel.stringValue == label)
        precondition(indicator.panel.frame.width == 250 && indicator.panel.frame.height == 56,
                     "Every state keeps the compact pill dimensions")
        precondition(indicator.panel.isVisible == (phase != .idle), "Idle must hide the pill")
        let view = indicator.panel.contentView!
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/indicator-\(name).png")
        try! bitmap.representation(using: .png, properties: [:])!.write(to: output)
    }
    for (name, isOn, phase, label) in cases where phase != .idle {
        indicator.update(isOn: isOn, phase: phase)
        indicator.showFeedback("Copied")
        precondition(indicator.statusLabel.stringValue == label,
                     "Feedback must not overwrite the \(name) microphone state")
        indicator.update(isOn: isOn, phase: phase)
        precondition(indicator.statusLabel.stringValue == label,
                     "Repeated \(name) updates must preserve the actual microphone state")
    }
    indicator.update(isOn: false, phase: .idle)
    precondition(!indicator.panel.isVisible, "Ending active state without feedback hides the pill")
    let longTarget = "A destination name that is much longer than the compact status pill"
    indicator.showFeedback("Inserted transcript into the original text field.", target: longTarget)
    precondition(indicator.statusLabel.stringValue == "Inserted into \(longTarget)",
                 "The full destination remains available for accessibility while text truncates visually")
    precondition(indicator.panel.frame.width == 250, "Long destination names cannot widen the pill")
    indicator.showFeedback("Paste sent, but insertion was not confirmed. Check the field; use Copy text if needed.", target: "Codex")
    precondition(indicator.statusLabel.stringValue == "Paste sent", "Unconfirmed delivery cannot claim insertion")
    indicator.update(isOn: true, phase: .recording)
    precondition(indicator.statusLabel.stringValue == "Listening",
                 "Starting recording must replace existing idle feedback")
    indicator.panel.orderOut(nil)
    print("PASS: compact indicator states rendered; idle hides; long destinations stay compact; feedback preserves microphone truth; no focus or mouse capture")
}
