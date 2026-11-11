import AppKit

// A disposable regular app that puts one empty window into full screen, standing in for an editor in full screen.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 400), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    window.title = "LocalFlow full-screen fixture"
    window.collectionBehavior = [.fullScreenPrimary]
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { window.toggleFullScreen(nil) }
    // Leave full screen and quit after the check has had time to run.
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(CommandLine.arguments.dropFirst().first ?? "8")!) {
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exit(0) }
    }
    app.run()
}
