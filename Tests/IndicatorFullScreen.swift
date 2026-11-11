import AppKit

// Shows the real recording indicator from an accessory process while another app is in full screen,
// then asks the window server whether the indicator is actually on screen in that space.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let indicator = MicrophoneIndicator()
    // The fixture's full-screen window, converted to Cocoa coordinates.
    func fullScreenFixtureFrame() -> NSRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let frames = windows.filter { ($0[kCGWindowOwnerName as String] as? String)?.contains("fullscreen-fixture") == true && ($0[kCGWindowLayer as String] as? Int) == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        guard let largest = frames.max(by: { $0.width * $0.height < $1.width * $1.height }), let primary = NSScreen.screens.first else { return nil }
        return NSRect(x: largest.minX, y: primary.frame.maxY - largest.maxY, width: largest.width, height: largest.height)
    }
    func indicatorOnScreen() -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowNumber as String] as? Int) == indicator.panel.windowNumber }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
        guard let fixture = fullScreenFixtureFrame(), let fixtureScreen = MicrophoneIndicator.screen(containing: NSPoint(x: fixture.midX, y: fixture.midY)) else {
            print("SKIP: the full-screen fixture is not the visible space; nothing to check")
            exit(2)
        }
        // As in the app: the destination field is in the full-screen window.
        indicator.preferredScreen = { MicrophoneIndicator.screen(containing: NSPoint(x: fixture.midX, y: fixture.midY)) }
        indicator.update(isOn: true, phase: .recording, target: "Fixture")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let sameDisplay = fixtureScreen.frame.contains(indicator.panel.frame)
            let visible = indicatorOnScreen() && indicator.panel.isOnActiveSpace && sameDisplay
            print("indicator visible on the full-screen app's display: \(visible) (onScreen=\(indicatorOnScreen()), onActiveSpace=\(indicator.panel.isOnActiveSpace), sameDisplay=\(sameDisplay), display=\(fixtureScreen.localizedName))")
            indicator.update(isOn: false, phase: .idle)
            exit(visible ? 0 : 1)
        }
    }
    app.run()
}
