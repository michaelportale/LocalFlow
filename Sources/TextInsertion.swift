import AppKit
import ApplicationServices
import os

private let insertionLog = Logger(subsystem: "local.michael.LocalFlow", category: "events")

struct AccessibilityReadBatch {
    private let copyAttribute: (AXUIElement, CFString, UnsafeMutablePointer<CFTypeRef?>) -> AXError
    private(set) var failed = false

    init(copyAttribute: @escaping (AXUIElement, CFString, UnsafeMutablePointer<CFTypeRef?>) -> AXError = AXUIElementCopyAttributeValue) {
        self.copyAttribute = copyAttribute
    }

    mutating func reset() { failed = false }

    mutating func prepare(_ element: AXUIElement) -> Bool {
        guard !failed else { return false }
        failed = AXUIElementSetMessagingTimeout(element, 0.15) != .success
        return !failed
    }

    mutating func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard !failed else { return nil }
        var value: CFTypeRef?
        switch copyAttribute(element, name as CFString, &value) {
        case .success: return value
        case .attributeUnsupported, .noValue, .notImplemented: return nil
        default:
            failed = true
            return nil
        }
    }
}

/// Finds what the user did to an inserted dictation: the field must still hold the exact text that
/// surrounded the insertion, so only the dictated span is ever extracted.
struct EditWindow: Equatable {
    let prefix: String
    let suffix: String

    init?(original: String, range: NSRange) {
        let ns = original as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length else { return nil }
        prefix = ns.substring(to: range.location)
        suffix = ns.substring(from: NSMaxRange(range))
    }

    /// A span is still the dictation only if it stays close to it, word for word (LCS similarity ≥ 0.7 and length within
    /// ±50%). An empty field after Send, or the next message typed into the same field, is not an edit.
    static func isEdit(of delivered: String, _ span: String) -> Bool {
        let words = { (t: String) in t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
        let a = words(delivered), b = words(span)
        guard !a.isEmpty, !b.isEmpty, Double(b.count) >= Double(a.count) * 0.5, Double(b.count) <= Double(a.count) * 1.5 + 2 else { return false }
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var diagonal = 0
            for (j, y) in b.enumerated() {
                let above = row[j + 1]
                row[j + 1] = x == y ? diagonal + 1 : max(row[j + 1], row[j])
                diagonal = above
            }
        }
        return 2 * Double(row[b.count]) / Double(a.count + b.count) >= 0.7
    }

    /// The dictated span as it is now, or nil when the surrounding text changed (sent, cleared, or moved).
    func span(in value: String) -> String? {
        let ns = value as NSString, p = (prefix as NSString).length, s = (suffix as NSString).length
        guard ns.length >= p + s, value.hasPrefix(prefix), value.hasSuffix(suffix) else { return nil }
        return ns.substring(with: NSRange(location: p, length: ns.length - p - s))
    }
}

struct PasteExpectation {
    let value: String?

    init(original: String?, range: NSRange?, ranges: [NSRange]?, text: String) {
        guard let original, let range,
              ranges == nil || ranges == [range],
              range.location >= 0, range.length >= 0,
              range.location <= (original as NSString).length,
              range.length <= (original as NSString).length - range.location else {
            value = nil
            return
        }
        let expected = (original as NSString).replacingCharacters(in: range, with: text)
        // An unchanged value cannot prove that the target handled a paste event.
        value = expected == original ? nil : expected
    }

    func isConfirmed(by observed: String?) -> Bool {
        guard let value else { return false }
        return observed == value
    }
}

/// Dictated text offered on the clipboard for one paste. The words are handed over only when something asks for them,
/// which shows whether anything read them at all.
final class StagedText: NSObject, NSPasteboardItemDataProvider {
    private let text: String
    /// System uptime of the first read. It may have been a clipboard manager, so it never proves an insertion.
    private(set) var readAt: TimeInterval?

    init(_ text: String) { self.text = text }

    /// Replaces the clipboard. The text stays on this Mac instead of syncing to the person's other devices.
    func write(to board: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        guard item.setDataProvider(self, forTypes: [.string]) else { return false }
        // Clipboard managers that follow nspasteboard.org skip items with this type.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        board.prepareForNewContents(with: .currentHostOnly)
        return board.writeObjects([item])
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if readAt == nil { readAt = ProcessInfo.processInfo.systemUptime }
        item.setString(text, forType: type)
    }
}

/// How long dictated text stays on the clipboard after the paste shortcut is sent. Times are seconds since then.
enum PasteWait {
    /// Putting the old clipboard back before a slow app reads it would paste the old clipboard into the field.
    /// `replaced` means the person copied something newer, so the words can no longer be read.
    static func isOver(elapsed: TimeInterval, readAt: TimeInterval?, replaced: Bool = false) -> Bool {
        guard let readAt else { return replaced || elapsed >= 3 }
        // The first read may not be the target's, so never cut its first second short.
        return elapsed >= max(1, readAt + 0.5)
    }

    static func result(wasRead: Bool, canConfirm: Bool) -> String {
        // A frozen app can still act on the shortcut later, so this cannot say that nothing was inserted.
        guard wasRead else { return "The app has not taken the paste. Check the field; use Copy text if needed." }
        return canConfirm
            ? "Paste sent, but insertion was not confirmed. Check the field; use Copy text if needed."
            : "Paste sent. This editor cannot confirm insertion. Check the field; use Copy text if needed."
    }
}

struct PendingPaste {
    private(set) var token: UUID?
    private var restoration: (() -> Void)?

    mutating func begin(restoring restoration: @escaping () -> Void) -> UUID {
        precondition(token == nil)
        let token = UUID()
        self.token = token
        self.restoration = restoration
        return token
    }

    mutating func complete(_ token: UUID) -> Bool {
        guard self.token == token else { return false }
        restoreNow()
        return true
    }

    mutating func restoreNow() {
        let restore = restoration
        token = nil
        restoration = nil
        restore?()
    }
}

@MainActor
final class TextInsertion {
    private var targetPID: pid_t?
    private var targetField: AXUIElement?
    private var selection: SelectionSnapshot?
    private let isTrusted: () -> Bool
    private let frontmostApplication: () -> NSRunningApplication?
    private let pasteboard: NSPasteboard
    private var reads = AccessibilityReadBatch()
    private(set) var targetName: String?
    /// Center of the captured field in Cocoa screen coordinates, used to show status on that display.
    private(set) var targetCenter: NSPoint?
    private(set) var captureMessage = "Focus an editable text field in another app before dictating."
    static let localFlowInFront = "LocalFlow’s window is in front. Click the text field you want, then press Right Option again."
    var onDelivery: ((String) -> Void)?
    /// Opt-in: after a confirmed insertion, watch only the inserted span for the user's fixes.
    var observeEdits: () -> Bool = { false }
    var onEditsSettled: ((_ delivered: String, _ edited: String) -> Void)?
    private var observation: (token: UUID, delivered: String, latest: String)?
    var busy: Bool { pendingPaste.token != nil }
    private var pendingPaste = PendingPaste()

    init(isTrusted: @escaping () -> Bool = AXIsProcessTrusted,
         frontmostApplication: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
         pasteboard: NSPasteboard = .general) {
        self.isTrusted = isTrusted
        self.frontmostApplication = frontmostApplication
        self.pasteboard = pasteboard
    }

    private func focusedField(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        guard reads.prepare(app), let value = attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let field = value as! AXUIElement
        return reads.prepare(field) ? field : nil
    }

    private func attribute(_ field: AXUIElement, _ name: String) -> CFTypeRef? {
        reads.value(field, name)
    }

    private func fieldIssue(_ field: AXUIElement) -> String? {
        let role = attribute(field, kAXRoleAttribute) as? String
        let subrole = attribute(field, kAXSubroleAttribute) as? String
        if subrole == kAXSecureTextFieldSubrole ||
            attribute(field, NSAccessibility.Attribute.containsProtectedContent.rawValue) as? Bool == true {
            return "This field is protected. Focus a regular text field before dictating."
        }
        // Custom and browser editors must expose an editable accessibility role.
        guard let role, [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else {
            return "No editable text field is focused. Click where you want to type, then try again."
        }
        if attribute(field, kAXEnabledAttribute) as? Bool == false ||
            attribute(field, kAXIsEditableAttribute) as? Bool == false {
            return "This field is not editable. Focus an editable text field before dictating."
        }
        return nil
    }

    private struct SelectionSnapshot: Equatable {
        let range: NSRange?
        let ranges: [NSRange]?
        let selectedText: String?
        let value: String?
    }

    private func range(_ value: CFTypeRef?) -> NSRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(axValue) == .cfRange, AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func snapshot(_ field: AXUIElement) -> SelectionSnapshot? {
        let result = SelectionSnapshot(
            range: range(attribute(field, kAXSelectedTextRangeAttribute)),
            ranges: (attribute(field, kAXSelectedTextRangesAttribute) as? [CFTypeRef])?.compactMap { range($0) },
            selectedText: attribute(field, kAXSelectedTextAttribute) as? String,
            value: attribute(field, kAXValueAttribute) as? String
        )
        return reads.failed ? nil : result
    }

    @discardableResult
    func capture() -> Bool {
        finishObservingEdits()
        // A pending paste still owns its captured target; leave it intact.
        guard !busy else {
            captureMessage = "The previous paste is still finishing. Try dictation again in a moment."
            return false
        }
        targetPID = nil
        targetField = nil
        selection = nil
        targetName = nil
        targetCenter = nil
        reads.reset()
        guard isTrusted() else {
            captureMessage = "Enable LocalFlow in System Settings → Privacy & Security → Accessibility, then focus a text field."
            return false
        }
        guard let app = frontmostApplication() else {
            captureMessage = "Focus an editable text field in another app before dictating."
            return false
        }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            captureMessage = Self.localFlowInFront
            return false
        }
        guard let field = focusedField(app.processIdentifier) else {
            captureMessage = reads.failed ? "The target app did not respond to Accessibility. Try again when it is ready." :
                "No accessible text field is focused in \(app.localizedName ?? "this app"). Click a text field, then try again."
            return false
        }
        let issue = fieldIssue(field)
        guard !reads.failed else {
            captureMessage = "Could not verify the target text field. Try again when the app is ready."
            return false
        }
        if let issue {
            captureMessage = issue
            return false
        }
        guard let capturedSelection = snapshot(field) else {
            captureMessage = "Could not read the text selection. Try again when the app is ready."
            return false
        }
        guard frontmostApplication()?.processIdentifier == app.processIdentifier,
              let current = focusedField(app.processIdentifier), CFEqual(current, field),
              snapshot(current) == capturedSelection else {
            captureMessage = "Focus or selection changed while starting. Focus your text field and try again."
            return false
        }
        targetPID = app.processIdentifier
        targetField = field
        selection = capturedSelection
        targetName = app.localizedName ?? "the focused app"
        targetCenter = center(of: field)
        captureMessage = "Ready to insert into \(targetName!)."
        return true
    }

    /// At finish, follow the field the user is in now (as Wispr does): if a different editable, unprotected field is
    /// focused, it becomes the destination and is revalidated before pasting like any capture. Otherwise the
    /// original destination stays. Returns true when the destination changed.
    @discardableResult
    func retargetToFocusedField() -> Bool {
        guard !busy, let pid = targetPID, let field = targetField else { return false }
        if frontmostApplication()?.processIdentifier == pid {
            reads.reset()
            if let current = focusedField(pid), CFEqual(current, field) { return false }
        }
        let saved = (targetPID, targetField, selection, targetName, targetCenter, captureMessage)
        guard capture() else {
            (targetPID, targetField, selection, targetName, targetCenter, captureMessage) = saved
            return false
        }
        insertionLog.log("destination moved to the field focused at finish: \(self.targetName ?? "unknown", privacy: .public)")
        return true
    }

    private func center(of field: AXUIElement) -> NSPoint? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(field, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              let extent = attribute(field, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(extent as! AXValue, .cgSize, &size),
              let primary = NSScreen.screens.first else { return nil }
        // Accessibility uses a top-left origin on the primary display; Cocoa uses bottom-left.
        return NSPoint(x: point.x + size.width / 2, y: primary.frame.maxY - (point.y + size.height / 2))
    }

    private func validationMessage(pid: pid_t, original: AXUIElement) -> String? {
        reads.reset()
        guard isTrusted(), frontmostApplication()?.processIdentifier == pid,
              let field = focusedField(pid), CFEqual(field, original), fieldIssue(field) == nil else {
            return "Focus changed or field is protected. Nothing inserted; use Copy text."
        }
        guard let current = snapshot(field), let selection else {
            return "Could not verify the text selection. Nothing inserted; use Copy text."
        }
        guard current == selection else {
            return "The text or selection changed. Nothing inserted; use Copy text."
        }
        return nil
    }

    /// Adds one leading space when the dictation would otherwise run into the previous word: "free?Yeah" → "free? Yeah".
    /// Nothing is added at the start of a field, after whitespace, or after an opening bracket, quote, slash, or dash.
    nonisolated static func joining(_ text: String, after previous: Character?) -> String {
        guard let previous, !previous.isWhitespace, !"([{\"'“‘/-–—".contains(previous),
              let first = text.first, first.isLetter || first.isNumber || "\"“(".contains(first) else { return text }
        return " " + text
    }

    /// The character just before the insertion point. Editors that hide their text fall back to the end of
    /// LocalFlow's own previous paste into the same field.
    private func precedingCharacter(pid: pid_t, field: AXUIElement) -> Character? {
        if let value = selection?.value, let range = selection?.range {
            guard range.location > 0, range.location <= (value as NSString).length else { return nil }
            return (value as NSString).substring(with: NSRange(location: range.location - 1, length: 1)).last
        }
        guard let last = lastPaste, last.pid == pid, CFEqual(last.field, field), Date().timeIntervalSince(last.time) < 600 else { return nil }
        return last.text.last
    }

    private var lastPaste: (pid: pid_t, field: AXUIElement, text: String, time: Date)?

    func insert(_ dictated: String) -> String {
        guard !busy else { return "Previous paste is still finishing. Use Copy text." }
        guard let pid = targetPID, let original = targetField else {
            return "Text ready. Automatic insertion needs Accessibility and a focused text field. Use Copy text."
        }
        if let message = validationMessage(pid: pid, original: original) { return message }
        let text = Self.joining(dictated, after: precedingCharacter(pid: pid, field: original))

        let board = pasteboard
        let savedCount = board.changeCount
        var saved: [NSPasteboardItem] = []
        // Don't clear a clipboard we cannot faithfully snapshot.
        for item in board.pasteboardItems ?? [] {
            let clone = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type) else {
                    return "Clipboard could not be preserved. Nothing inserted; use Copy text."
                }
                clone.setData(data, forType: type)
            }
            saved.append(clone)
        }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            return "Could not prepare paste. Use Copy text."
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        if let message = validationMessage(pid: pid, original: original) { return message }
        // A copy made since the snapshot would be lost.
        guard board.changeCount == savedCount else { return "Clipboard could not be preserved. Nothing inserted; use Copy text." }
        let stagedText = StagedText(text)
        guard stagedText.write(to: board) else {
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
            return "Could not stage paste. Use Copy text."
        }
        let staged = board.changeCount
        let operation = pendingPaste.begin {
            if shouldRestoreClipboard(stagedCount: staged, currentCount: board.changeCount) {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        let expected = PasteExpectation(original: selection?.value, range: selection?.range,
                                       ranges: selection?.ranges, text: text)
        let sent = ProcessInfo.processInfo.systemUptime
        // Target the captured process; never simulate Return/Send.
        down.postToPid(pid)
        up.postToPid(pid)
        lastPaste = (pid, original, text, Date())
        let window = selection.flatMap { s in s.value.flatMap { value in s.range.flatMap { EditWindow(original: value, range: $0) } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.checkDelivery(operation, pid: pid, field: original, expected: expected, staged: stagedText, stagedCount: staged, sent: sent, text: text, window: window)
        }
        return "Pasting into the original text field…"
    }

    private func checkDelivery(_ operation: UUID, pid: pid_t, field: AXUIElement,
                               expected: PasteExpectation, staged: StagedText, stagedCount: Int, sent: TimeInterval, text: String, window: EditWindow?) {
        guard pendingPaste.token == operation else { return }
        if expected.value != nil {
            reads.reset()
            if isTrusted(), frontmostApplication()?.processIdentifier == pid,
               let current = focusedField(pid), CFEqual(current, field), fieldIssue(current) == nil,
               expected.isConfirmed(by: attribute(current, kAXValueAttribute) as? String), !reads.failed {
                if pendingPaste.complete(operation) {
                    onDelivery?("Inserted transcript into the original text field.")
                    if observeEdits(), let window { startObservingEdits(pid: pid, field: field, window: window, delivered: text) }
                }
                return
            }
        }
        if PasteWait.isOver(elapsed: ProcessInfo.processInfo.systemUptime - sent, readAt: staged.readAt.map { $0 - sent },
                            replaced: pasteboard.changeCount != stagedCount) {
            // The next dictation must not add a space after words that never arrived.
            if staged.readAt == nil { lastPaste = nil }
            let message = PasteWait.result(wasRead: staged.readAt != nil, canConfirm: expected.value != nil)
            if pendingPaste.complete(operation) { onDelivery?(message) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.checkDelivery(operation, pid: pid, field: field, expected: expected, staged: staged, stagedCount: stagedCount, sent: sent, text: text, window: window)
        }
    }

    /// Polls the same field every second for up to 90 s while the text around the insertion is unchanged.
    /// Stops when the field is sent or cleared, focus moves, or the next dictation starts.
    private func startObservingEdits(pid: pid_t, field: AXUIElement, window: EditWindow, delivered: String) {
        finishObservingEdits()
        let token = UUID()
        observation = (token, delivered, delivered)
        let deadline = Date().addingTimeInterval(90)
        func poll() {
            guard observation?.token == token else { return }
            // Consent is checked before every read: turning learning off ends observation at once, unsaved.
            guard observeEdits() else { observation = nil; return }
            reads.reset()
            guard Date() < deadline, frontmostApplication()?.processIdentifier == pid, let current = focusedField(pid), CFEqual(current, field),
                  let value = attribute(current, kAXValueAttribute) as? String, let span = window.span(in: value),
                  EditWindow.isEdit(of: delivered, span) else {
                finishObservingEdits()
                return
            }
            observation?.latest = span
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { poll() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { poll() }
    }

    func finishObservingEdits() {
        guard let observation else { return }
        self.observation = nil
        guard observeEdits() else { return }
        if observation.latest != observation.delivered { onEditsSettled?(observation.delivered, observation.latest) }
    }

    func restoreClipboardNow() { pendingPaste.restoreNow() }
}
