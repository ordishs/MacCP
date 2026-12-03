import AppKit
import Foundation

public enum ConfirmationDecision: Sendable, Equatable {
    case approved
    case declined
    case timedOut
}

public struct ConfirmationRequest: Sendable, Equatable {
    public let heading: String
    public let fields: [(label: String, value: String)]
    public let body: String

    public init(heading: String, fields: [(label: String, value: String)], body: String) {
        self.heading = heading
        self.fields = fields
        self.body = body
    }

    public static func == (lhs: ConfirmationRequest, rhs: ConfirmationRequest) -> Bool {
        lhs.heading == rhs.heading && lhs.body == rhs.body && lhs.fields.map { "\($0.label)\u{0}\($0.value)" } == rhs.fields.map { "\($0.label)\u{0}\($0.value)" }
    }

    public var rendered: String {
        let header = fields.map { "\($0.label): \($0.value)" }.joined(separator: "\n")

        return header + "\n\n" + body
    }
}

public protocol Confirming: Sendable {
    func confirm(_ request: ConfirmationRequest, timeout: TimeInterval) async -> ConfirmationDecision
}

actor AsyncMutex {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !locked {
            locked = true

            return
        }

        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

public final class AlertConfirmer: Confirming {
    private let mutex = AsyncMutex()

    public init() {}

    public func confirm(_ request: ConfirmationRequest, timeout: TimeInterval) async -> ConfirmationDecision {
        await mutex.lock()
        let decision = await MainActor.run { Self.present(request, timeout: timeout) }
        await mutex.unlock()

        return decision
    }

    @MainActor
    private static func present(_ request: ConfirmationRequest, timeout: TimeInterval) -> ConfirmationDecision {
        NSApp.activate(ignoringOtherApps: true)
        NSSound.beep()

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = request.heading
        alert.informativeText = "Review the exact content below. Nothing is sent unless you click Send. Cancel is the default."

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 240))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let textView = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = request.rendered
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        alert.accessoryView = scroll

        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Send")
        alert.window.level = .floating

        var expired = false
        let timer = Timer(timeInterval: timeout, repeats: false) { _ in
            expired = true
            NSApp.abortModal()
        }
        RunLoop.main.add(timer, forMode: .common)

        let response = alert.runModal()
        timer.invalidate()

        if expired {
            return .timedOut
        }

        return response == .alertSecondButtonReturn ? .approved : .declined
    }
}
