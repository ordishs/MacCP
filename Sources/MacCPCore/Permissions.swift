import ApplicationServices
import AppKit
import Contacts
import EventKit
import Foundation

public enum PermissionStatus: String, Sendable, Equatable {
    case granted
    case denied
    case notRequested
    case unavailable
}

public enum FileAccess: Sendable, Equatable {
    case readable
    case denied
    case missing
}

public enum SettingsPane: String, Sendable {
    case fullDiskAccess = "Privacy_AllFiles"
    case calendars = "Privacy_Calendars"
    case reminders = "Privacy_Reminders"
    case contacts = "Privacy_Contacts"
    case automation = "Privacy_Automation"

    public var url: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")!
    }
}

public struct PermissionItem: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case mailIndex
        case messagesDatabase
        case whatsappDatabase
        case notesDatabase
        case calendar
        case reminders
        case contacts
        case mailAutomation
    }

    public let kind: Kind
    public let title: String
    public let status: PermissionStatus
    public let detail: String
    public let neededBy: [String]
    public let pane: SettingsPane

    public var needed: Bool { !neededBy.isEmpty }

    public var problem: Bool { needed && status != .granted }

    public var canPrompt: Bool {
        switch kind {
        case .calendar, .reminders, .contacts, .mailAutomation:
            return problem && (status == .notRequested || (kind == .mailAutomation && status == .unavailable))
        case .mailIndex, .messagesDatabase, .whatsappDatabase, .notesDatabase:
            return false
        }
    }

    public var needsSettings: Bool {
        problem && !canPrompt
    }
}

public struct PermissionProbes: Sendable {
    public var file: @Sendable (String) -> FileAccess
    public var calendar: @Sendable () -> PermissionStatus
    public var reminders: @Sendable () -> PermissionStatus
    public var contacts: @Sendable () -> PermissionStatus
    public var mailAutomation: @Sendable (Bool) -> PermissionStatus
    public var mailRunning: @Sendable () -> Bool
    public var launchMail: @Sendable () -> Void
    public var requestCalendar: @Sendable () async -> Void
    public var requestReminders: @Sendable () async -> Void
    public var requestContacts: @Sendable () async -> Void

    public static let live = PermissionProbes(
        file: { path in
            let descriptor = open(path, O_RDONLY)

            if descriptor >= 0 {
                close(descriptor)

                return .readable
            }

            return errno == ENOENT ? .missing : .denied
        },
        calendar: {
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return .granted
            case .notDetermined: return .notRequested
            default: return .denied
            }
        },
        reminders: {
            switch EKEventStore.authorizationStatus(for: .reminder) {
            case .fullAccess: return .granted
            case .notDetermined: return .notRequested
            default: return .denied
            }
        },
        contacts: {
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized: return .granted
            case .notDetermined: return .notRequested
            default: return .denied
            }
        },
        mailAutomation: { ask in
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.mail")

            guard let descriptor = target.aeDesc else { return .unavailable }

            let result = AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, ask)

            switch Int(result) {
            case 0: return .granted
            case -1743: return .denied
            case -1744: return .notRequested
            default: return .unavailable
            }
        },
        mailRunning: {
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty
        },
        launchMail: {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else { return }

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true

            let done = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in done.signal() }
            _ = done.wait(timeout: .now() + 10)
        },
        requestCalendar: {
            _ = try? await EKEventStore().requestFullAccessToEvents()
        },
        requestReminders: {
            _ = try? await EKEventStore().requestFullAccessToReminders()
        },
        requestContacts: {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
    )
}

public struct PermissionChecker: Sendable {
    public let probes: PermissionProbes
    public let mailIndexPath: String
    public let messagesPath: String
    public let whatsappPath: String
    public let notesPath: String
    public let config: ConfigStore

    public init(
        config: ConfigStore,
        probes: PermissionProbes = .live,
        mailIndexPath: String = NSHomeDirectory() + "/Library/Mail/V10/MailData/Envelope Index",
        messagesPath: String = NSHomeDirectory() + "/Library/Messages/chat.db",
        whatsappPath: String = WhatsAppDatabase().path,
        notesPath: String = NotesDatabase().path
    ) {
        self.config = config
        self.probes = probes
        self.mailIndexPath = mailIndexPath
        self.messagesPath = messagesPath
        self.whatsappPath = whatsappPath
        self.notesPath = notesPath
    }

    static let toolGroups: [(PermissionItem.Kind, [String])] = [
        (.mailIndex, ["mail_list_mailboxes", "mail_list_messages", "mail_read_message", "mail_search"]),
        (.messagesDatabase, ["messages_list_chats", "messages_recent"]),
        (.whatsappDatabase, ["whatsapp_list_chats", "whatsapp_recent"]),
        (.notesDatabase, ["notes_list_folders", "notes_search", "notes_read"]),
        (.calendar, ["calendar_list_calendars", "calendar_list_events"]),
        (.reminders, ["reminders_list"]),
        (.contacts, ["contacts_lookup"]),
        (.mailAutomation, ["mail_send"])
    ]

    func neededBy(_ kind: PermissionItem.Kind) -> [String] {
        let enabled = config.current.enabledTools

        return (Self.toolGroups.first { $0.0 == kind }?.1 ?? []).filter { enabled.contains($0) }
    }

    func fileItem(kind: PermissionItem.Kind, title: String, path: String) -> PermissionItem {
        let access = probes.file(path)
        let needed = neededBy(kind)

        switch access {
        case .readable:
            return PermissionItem(kind: kind, title: title, status: .granted, detail: "Readable.", neededBy: needed, pane: .fullDiskAccess)
        case .missing:
            return PermissionItem(kind: kind, title: title, status: .unavailable, detail: "The file does not exist on this Mac, so there is nothing to read yet.", neededBy: needed, pane: .fullDiskAccess)
        case .denied:
            return PermissionItem(kind: kind, title: title, status: .denied, detail: "macOS blocks MacCP from reading it. Add MacCP under Full Disk Access, then quit and reopen MacCP.", neededBy: needed, pane: .fullDiskAccess)
        }
    }

    public func check() -> [PermissionItem] {
        let calendar = probes.calendar()
        let calendarDetail: String

        switch calendar {
        case .granted: calendarDetail = "Full access granted."
        case .notRequested: calendarDetail = "Not asked yet. Choose Request Access to show the macOS prompt."
        case .denied: calendarDetail = "Refused or limited. macOS will not ask again: enable MacCP under Calendars in System Settings."
        case .unavailable: calendarDetail = "Unknown."
        }

        let reminders = probes.reminders()
        let remindersDetail: String

        switch reminders {
        case .granted: remindersDetail = "Full access granted."
        case .notRequested: remindersDetail = "Not asked yet. Choose Request Access to show the macOS prompt."
        case .denied: remindersDetail = "Refused or limited. macOS will not ask again: enable MacCP under Reminders in System Settings."
        case .unavailable: remindersDetail = "Unknown."
        }

        let contacts = probes.contacts()
        let contactsDetail: String

        switch contacts {
        case .granted: contactsDetail = "Access granted."
        case .notRequested: contactsDetail = "Not asked yet. Choose Request Access to show the macOS prompt."
        case .denied: contactsDetail = "Refused. macOS will not ask again: enable MacCP under Contacts in System Settings."
        case .unavailable: contactsDetail = "Unknown."
        }

        let running = probes.mailRunning()
        let mail = running ? probes.mailAutomation(false) : PermissionStatus.unavailable
        let mailDetail: String

        switch (running, mail) {
        case (false, _): mailDetail = "Mail is not running, so macOS cannot say. Request Access starts Mail in the background and asks."
        case (_, .granted): mailDetail = "MacCP may control Mail."
        case (_, .notRequested): mailDetail = "Not asked yet. Choose Request Access to show the macOS prompt."
        case (_, .denied): mailDetail = "Refused. macOS will not ask again: enable Mail under MacCP in Automation in System Settings."
        case (_, .unavailable): mailDetail = "macOS did not answer."
        }

        return [
            fileItem(kind: .mailIndex, title: "Mail messages (Full Disk Access)", path: mailIndexPath),
            fileItem(kind: .messagesDatabase, title: "Messages chats (Full Disk Access)", path: messagesPath),
            fileItem(kind: .whatsappDatabase, title: "WhatsApp chats (Full Disk Access)", path: whatsappPath),
            fileItem(kind: .notesDatabase, title: "Notes (Full Disk Access)", path: notesPath),
            PermissionItem(kind: .calendar, title: "Calendar", status: calendar, detail: calendarDetail, neededBy: neededBy(.calendar), pane: .calendars),
            PermissionItem(kind: .reminders, title: "Reminders", status: reminders, detail: remindersDetail, neededBy: neededBy(.reminders), pane: .reminders),
            PermissionItem(kind: .contacts, title: "Contacts", status: contacts, detail: contactsDetail, neededBy: neededBy(.contacts), pane: .contacts),
            PermissionItem(kind: .mailAutomation, title: "Control Mail (needed to send)", status: mail, detail: mailDetail, neededBy: neededBy(.mailAutomation), pane: .automation)
        ]
    }

    public static func problemCount(_ items: [PermissionItem]) -> Int {
        items.filter { $0.problem }.count
    }

    public static func render(_ items: [PermissionItem]) -> String {
        items.map { item in
            let mark: String

            switch (item.status, item.needed) {
            case (.granted, _): mark = "✓"
            case (_, false): mark = "–"
            default: mark = "✗"
            }

            var text = "\(mark) \(item.title)\n    \(item.detail)"

            if item.needed {
                text += "\n    Needed by: \(item.neededBy.joined(separator: ", "))"
            } else {
                text += "\n    No enabled tool needs this."
            }

            return text
        }.joined(separator: "\n\n")
    }

    @discardableResult
    public func requestMissing() async -> [PermissionItem] {
        let items = check()

        if items.contains(where: { $0.kind == .calendar && $0.canPrompt }) {
            await probes.requestCalendar()
        }

        if items.contains(where: { $0.kind == .reminders && $0.canPrompt }) {
            await probes.requestReminders()
        }

        if items.contains(where: { $0.kind == .contacts && $0.canPrompt }) {
            await probes.requestContacts()
        }

        if items.contains(where: { $0.kind == .mailAutomation && $0.canPrompt }) {
            let launch = probes.launchMail
            let ask = probes.mailAutomation
            let running = probes.mailRunning

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    if !running() {
                        launch()
                    }

                    _ = ask(true)
                    continuation.resume()
                }
            }
        }

        return check()
    }

    public func firstSettingsPane(_ items: [PermissionItem]) -> SettingsPane? {
        items.first { $0.needsSettings }?.pane
    }
}
