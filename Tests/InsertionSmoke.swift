import AppKit
import ApplicationServices

private var stopFixtureOnFailure: (() -> Void)?

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        stopFixtureOnFailure?()
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
    print("PASS: \(message)")
}

@MainActor
private final class ClipboardTextView: NSTextView {
    var board: NSPasteboard!
    var pasteCount = 0
    var ignoresPaste = false
    var pasteDelay: TimeInterval = 0

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(setAccessibilitySelectedText(_:)) { return false }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func paste(_ sender: Any?) {
        if ignoresPaste { return }
        // An app that is busy when the shortcut arrives reads the clipboard late.
        if pasteDelay > 0 { Thread.sleep(forTimeInterval: pasteDelay) }
        pasteCount += 1
        if let text = board.string(forType: .string) {
            insertText(text, replacementRange: selectedRange())
        }
    }
}

// Separate process: AX requests must be served by a running AppKit event loop.
@MainActor
private final class InsertionFixture {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 480, height: 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let first = ClipboardTextView(frame: NSRect(x: 20, y: 190, width: 440, height: 70))
    let second = ClipboardTextView(frame: NSRect(x: 20, y: 110, width: 210, height: 60))
    let clipboard = ClipboardTextView(frame: NSRect(x: 250, y: 110, width: 210, height: 60))
    let secure = NSSecureTextField(frame: NSRect(x: 20, y: 60, width: 210, height: 24))
    let button = NSButton(title: "Non-text focus", target: nil, action: nil)

    init(boardName: String) {
        NSApplication.shared.setActivationPolicy(.regular)
        window.title = "LocalFlow insertion test fixture"
        window.isReleasedWhenClosed = false
        clipboard.board = NSPasteboard(name: NSPasteboard.Name(boardName))
        for view in [first, second, clipboard] {
            view.board = clipboard.board
            view.isRichText = false
            view.font = .systemFont(ofSize: 18)
            window.contentView!.addSubview(view)
        }
        window.contentView!.addSubview(secure)
        button.frame = NSRect(x: 250, y: 60, width: 200, height: 28)
        window.contentView!.addSubview(button)
        let menu = NSMenu()
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu!.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(edit)
        NSApp.mainMenu = menu
    }

    func handle(_ command: String) {
        switch command {
        case "first":
            first.pasteCount = 0
            first.string = "before SELECT after"
            second.string = "untouched"
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeFirstResponder(first)
            first.setSelectedRange(NSRange(location: 7, length: 6))
        case "second": window.makeFirstResponder(second)
        case "secure": window.makeFirstResponder(secure)
        case "none": window.makeFirstResponder(nil)
        case "button": window.makeFirstResponder(button)
        case "move": first.setSelectedRange(NSRange(location: 0, length: 0))
        case "edit":
            first.string = "edited SELECT after"
            first.setSelectedRange(NSRange(location: 7, length: 6))
        case "clipboard":
            clipboard.pasteCount = 0
            clipboard.string = "alpha BETA gamma"
            window.makeFirstResponder(clipboard)
            clipboard.setSelectedRange(NSRange(location: 6, length: 4))
        case "ignoring": clipboard.ignoresPaste = true
        case "slow": clipboard.ignoresPaste = false; clipboard.pasteDelay = 1.6
        case "quit": NSApp.terminate(nil)
        default: break
        }
        let state = ["first": first.string, "second": second.string, "clipboard": clipboard.string,
                     "firstPasteCount": String(first.pasteCount), "clipboardPasteCount": String(clipboard.pasteCount)]
        let data = try! JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    func run() {
        DispatchQueue.global().async { [self] in
            while let command = readLine() {
                DispatchQueue.main.async { self.handle(command) }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        NSApp.run()
    }
}

private final class FixtureProcess {
    let process = Process()
    let commands = Pipe()
    let replies = Pipe()

    init(boardName: String) throws {
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--fixture", boardName]
        process.standardInput = commands
        process.standardOutput = replies
        try process.run()
    }

    func send(_ command: String) -> [String: String] {
        commands.fileHandleForWriting.write(Data((command + "\n").utf8))
        var data = Data()
        while true {
            var descriptor = pollfd(fd: replies.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            checkIO(poll(&descriptor, 1, 5000) > 0, "fixture did not reply to \(command)")
            let byte = replies.fileHandleForReading.readData(ofLength: 1)
            checkIO(!byte.isEmpty, "fixture exited while handling \(command)")
            if byte == Data([10]) { break }
            data.append(byte)
        }
        return try! JSONSerialization.jsonObject(with: data) as! [String: String]
    }

    private func checkIO(_ condition: Bool, _ message: String) {
        if !condition {
            stop()
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    func stop() {
        try? commands.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
}

@main
enum InsertionSmoke {
    @MainActor static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--fixture" {
            InsertionFixture(boardName: CommandLine.arguments[2]).run()
            return
        }
        let denied = TextInsertion(isTrusted: { false }, frontmostApplication: {
            fatalError("Missing permission must not inspect the frontmost application")
        })
        check(!denied.capture(), "capture rejects missing Accessibility permission immediately")
        check(denied.captureMessage.contains("Accessibility"), "permission failure explains how to enable Accessibility")
        check(denied.targetName == nil, "failed capture retains no target")
        check(denied.insert("must not insert").contains("Use Copy"), "failed capture cannot insert")
        let ownApp = TextInsertion(isTrusted: { true }, frontmostApplication: { NSRunningApplication.current })
        check(!ownApp.capture(), "LocalFlow's own process cannot become an insertion target")
        let noApp = TextInsertion(isTrusted: { true }, frontmostApplication: { nil })
        check(!noApp.capture(), "missing frontmost app cannot become an insertion target")
        checkAccessibilityFailures()
        checkPasteConfirmation()
        checkStagedText()

        guard CommandLine.arguments.contains("--native") else {
            print("PASS: pure insertion checks only; native window/focus tests require explicit --native")
            return
        }
        guard AXIsProcessTrusted() else {
            print("SKIP: native AX fixture checks need Accessibility permission for this test runner; no permission settings were changed")
            print("SKIP: paste delivery, caret/value/focus changes, protected field, and private-clipboard restoration")
            return
        }
        runNativeChecks()
    }

    private static func checkAccessibilityFailures() {
        // These transport seams never query another app or require AX permission.
        let element = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        for error: AXError in [.cannotComplete, .invalidUIElement, .apiDisabled, .failure] {
            var attempts = 0
            var reads = AccessibilityReadBatch { _, _, value in
                attempts += 1
                if attempts == 1 { return error }
                value.pointee = "must not read" as CFString
                return .success
            }
            _ = reads.value(element, kAXSelectedTextRangeAttribute)
            _ = reads.value(element, kAXValueAttribute)
            check(reads.failed && attempts == 1, "AX read error \(error.rawValue) aborts the batch after one call")
            reads.reset()
            check(reads.value(element, kAXValueAttribute) as? String == "must not read" && !reads.failed,
                  "a fresh capture can retry after AX error \(error.rawValue)")
        }
        for optionalError: AXError in [.attributeUnsupported, .noValue, .notImplemented] {
            var attempts = 0
            var reads = AccessibilityReadBatch { _, _, value in
                attempts += 1
                if attempts == 1 { return optionalError }
                value.pointee = "supported value" as CFString
                return .success
            }
            _ = reads.value(element, kAXSelectedTextRangesAttribute)
            check(reads.value(element, kAXValueAttribute) as? String == "supported value" && !reads.failed,
                  "unsupported optional AX data \(optionalError.rawValue) preserves editor compatibility")
        }
    }

    private static func checkPasteConfirmation() {
        check(TextInsertion.joining("Yeah, so", after: "?") == " Yeah, so", "back-to-back dictations get one separating space")
        check(TextInsertion.joining("then", after: "d") == " then", "a dictation after a word is not glued to it")
        check(TextInsertion.joining("Yeah", after: " ") == "Yeah" && TextInsertion.joining("Yeah", after: "\n") == "Yeah", "no double space after whitespace")
        check(TextInsertion.joining("Yeah", after: nil) == "Yeah", "no space at the start of a field")
        check(TextInsertion.joining("note", after: "(") == "note" && TextInsertion.joining("swift", after: "/") == "swift", "no space after an opening bracket or path slash")
        check(TextInsertion.joining(", and more", after: "d") == ", and more" && TextInsertion.joining("?", after: "d") == "?", "punctuation attaches to the previous word")
        let replacement = PasteExpectation(original: "alpha BETA gamma", range: NSRange(location: 6, length: 4), ranges: nil, text: "pasted")
        check(replacement.value == "alpha pasted gamma", "paste expectation replaces the selected text")
        check(!replacement.isConfirmed(by: "alpha BETA gamma"), "an unchanged field cannot report insertion despite a successful AX setter reply")
        check(!replacement.isConfirmed(by: nil), "missing readback cannot report insertion")
        check(replacement.isConfirmed(by: "alpha pasted gamma"), "exact changed value confirms insertion")
        check(!replacement.isConfirmed(by: "alpha pasted pasted gamma"), "duplicated or unexpected text cannot report correct insertion")
        let unicode = PasteExpectation(original: "A😀B", range: NSRange(location: 1, length: 2), ranges: nil, text: "é🦊")
        check(unicode.value == "Aé🦊B", "AX selection replacement uses UTF-16 offsets, including surrogate pairs")
        let caret = PasteExpectation(original: "A😀B", range: NSRange(location: 3, length: 0), ranges: nil, text: "!")
        check(caret.value == "A😀!B", "a caret after a surrogate pair inserts at the correct position")
        for range: NSRange? in [nil, NSRange(location: NSNotFound, length: 0), NSRange(location: 0, length: 99), NSRange(location: -1, length: 1)] {
            check(PasteExpectation(original: "abc", range: range, ranges: nil, text: "x").value == nil,
                  "missing or invalid AX range leaves delivery unconfirmed")
        }
        check(PasteExpectation(original: nil, range: NSRange(location: 0, length: 0), ranges: nil, text: "x").value == nil,
              "missing original value leaves delivery unconfirmed")
        check(PasteExpectation(original: "abc", range: NSRange(location: 0, length: 1), ranges: [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)], text: "x").value == nil,
              "multiple selections cannot be confirmed from one replacement range")
        check(PasteExpectation(original: "abc", range: NSRange(location: 0, length: 3), ranges: nil, text: "abc").value == nil,
              "replacing text with itself cannot falsely prove event delivery")

        var pending = PendingPaste()
        var restored: [String] = []
        let first = pending.begin { restored.append("first") }
        pending.restoreNow()
        check(pending.token == nil && restored == ["first"], "manual restoration invalidates the pending receipt")
        let second = pending.begin { restored.append("second") }
        check(!pending.complete(first) && restored == ["first"] && pending.token == second,
              "a stale receipt cannot restore or finish a newer paste")
        check(pending.complete(second) && restored == ["first", "second"] && pending.token == nil,
              "the current receipt restores its clipboard exactly once")
        check(!pending.complete(second) && restored == ["first", "second"], "duplicate completion cannot repeat restoration")
        check(shouldRestoreClipboard(stagedCount: 8, currentCount: 8), "unchanged staged clipboard is restored")
        check(!shouldRestoreClipboard(stagedCount: 8, currentCount: 9), "a newer clipboard copy is preserved")
    }

    private static func checkStagedText() {
        let board = NSPasteboard(name: NSPasteboard.Name("localflow-staged-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let staged = StagedText("dictated words")
        check(staged.write(to: board), "dictated text is staged")
        check(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true, "clipboard managers are told the text is temporary")
        check(staged.readAt == nil, "looking at the clipboard's types is not a read")
        check(board.string(forType: .string) == "dictated words", "a paste receives the dictated words")
        check(staged.readAt != nil, "reading the words is noticed")
        board.clearContents()
        check(board.string(forType: .string) == nil, "restoring removes the dictated words")

        check(!PasteWait.isOver(elapsed: 0.9, readAt: 0.1), "an early read may be a clipboard manager's, so the target still gets its full second")
        check(PasteWait.isOver(elapsed: 1.0, readAt: 0.1), "a read paste settles after one second")
        check(!PasteWait.isOver(elapsed: 1.5, readAt: nil), "an unread paste keeps its words on the clipboard for a slow app")
        check(!PasteWait.isOver(elapsed: 2.3, readAt: 2.0) && PasteWait.isOver(elapsed: 2.5, readAt: 2.0), "a late read leaves time to confirm the result")
        check(PasteWait.isOver(elapsed: 3.0, readAt: nil), "an app that never reads cannot hold the clipboard")
        check(PasteWait.isOver(elapsed: 0.2, readAt: nil, replaced: true), "a newer copy ends the wait, because the words can no longer be read")
        check(!PasteWait.isOver(elapsed: 0.2, readAt: 0.1, replaced: true), "a newer copy does not cut short a paste that was read")
        let unread = PasteWait.result(wasRead: false, canConfirm: true)
        check(unread.contains("has not taken the paste") && !unread.contains("Nothing inserted"), "an unread paste never claims that nothing will be inserted: the app may still act on it")
        check(PasteWait.result(wasRead: true, canConfirm: true).hasPrefix("Paste sent") && PasteWait.result(wasRead: true, canConfirm: false).hasPrefix("Paste sent"),
              "a read alone never claims insertion")
    }

    @MainActor private static func runNativeChecks() {
        let board = NSPasteboard(name: NSPasteboard.Name("localflow-insertion-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let fixture: FixtureProcess
        do { fixture = try FixtureProcess(boardName: board.name.rawValue) }
        catch { fputs("FAIL: cannot launch native insertion fixture: \(error)\n", stderr); exit(1) }
        stopFixtureOnFailure = { fixture.stop() }
        defer { fixture.stop(); stopFixtureOnFailure = nil }
        var allowFixture = true
        let insertion = TextInsertion(frontmostApplication: {
            guard allowFixture,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.process.processIdentifier else { return nil }
            return NSRunningApplication(processIdentifier: fixture.process.processIdentifier)
        }, pasteboard: board)
        var deliveries: [String] = []
        insertion.onDelivery = { deliveries.append($0) }
        _ = fixture.send("first")
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.process.processIdentifier else {
            print("SKIP: macOS did not allow the isolated fixture to become frontmost")
            return
        }
        check(insertion.capture(), "native AX text area capture succeeds")
        check(insertion.targetName != nil, "successful capture identifies the target app")
        let result = insertion.insert("dictation")
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        check(fixture.send("state")["first"] == "before dictation after", "insertion replaces the original selected text: \(result)")
        check(fixture.send("state")["firstPasteCount"] == "1", "one paste delivers text without trusting the ineffective AX selected-text setter")
        check(deliveries.last?.contains("Inserted transcript") == true, "native readback confirms delivery asynchronously")

        for change in ["move", "edit", "second", "none"] {
            _ = fixture.send("first")
            check(insertion.capture(), "capture before \(change)")
            _ = fixture.send(change)
            let before = fixture.send("state")
            let message = insertion.insert("must not insert")
            check(message.contains("Nothing inserted"), "\(change) blocks insertion")
            check(fixture.send("state") == before, "\(change) leaves every fixture field unchanged")
        }
        _ = fixture.send("first")
        check(insertion.capture(), "capture before app changes")
        allowFixture = false
        check(insertion.insert("must not insert").contains("Nothing inserted"), "changed frontmost app blocks insertion")
        allowFixture = true
        check(fixture.send("state")["first"] == "before SELECT after", "changed frontmost app preserves text")

        for target in ["secure", "button", "none"] {
            _ = fixture.send("first")
            check(insertion.capture(), "valid target exists before rejected \(target) capture")
            _ = fixture.send(target)
            check(!insertion.capture(), "\(target) target is rejected before dictation")
            check(insertion.targetName == nil, "\(target) capture clears the previous target")
            check(insertion.insert("must not insert").contains("Use Copy"), "\(target) cannot reuse the previous target")
        }

        board.clearContents()
        board.setString("original private clipboard", forType: .string)
        _ = fixture.send("clipboard")
        check(insertion.capture(), "clipboard-only native field is captured")
        check(insertion.insert("pasted").contains("Pasting"), "delivery starts with a single paste request")
        let pendingTarget = insertion.targetName
        check(insertion.busy && !insertion.capture(), "a pending paste prevents a second dictation capture")
        check(pendingTarget != nil && insertion.targetName == pendingTarget, "a rejected capture during a pending paste keeps the pending paste's target")
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        check(fixture.send("state")["clipboard"] == "alpha pasted gamma", "native paste replaces the captured selection")
        check(fixture.send("state")["clipboardPasteCount"] == "1", "verification never sends another paste")
        check(board.string(forType: .string) == "original private clipboard", "paste restores the previous clipboard")
        check(!insertion.busy, "clipboard restoration clears busy state")

        _ = fixture.send("clipboard")
        check(insertion.capture(), "capture before clipboard changes")
        _ = insertion.insert("pasted again")
        board.clearContents()
        board.setString("new copy", forType: .string)
        insertion.restoreClipboardNow()
        check(board.string(forType: .string) == "new copy", "restoration preserves a newer copy")
        board.clearContents()
        board.setString("original private clipboard", forType: .string)
        _ = fixture.send("clipboard")
        _ = fixture.send("ignoring")
        check(insertion.capture(), "capture before an ignored paste")
        _ = insertion.insert("never read")
        RunLoop.current.run(until: Date().addingTimeInterval(3.3))
        check(deliveries.last?.contains("has not taken the paste") == true, "an app that ignores the paste is reported")
        check(board.string(forType: .string) == "original private clipboard", "an ignored paste still restores the clipboard")

        _ = fixture.send("clipboard")
        _ = fixture.send("slow")
        check(insertion.capture(), "capture before a slow paste")
        _ = insertion.insert("slow words")
        RunLoop.current.run(until: Date().addingTimeInterval(3.3))
        check(fixture.send("state")["clipboard"] == "alpha slow words gamma", "a slow app pastes the dictation, not the old clipboard")
        check(deliveries.last?.contains("Inserted transcript") == true, "a slow paste is still confirmed")
        check(board.string(forType: .string) == "original private clipboard", "a slow paste still restores the clipboard")
        print("PASS: native checks used only the isolated fixture and private clipboard; no microphone used")
    }
}
