import EventKit
import XCTest
@testable import MacCPCore

final class FakeSystem: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    var files: [String: FileAccess] = [:]
    var calendar: PermissionStatus = .granted
    var mail: PermissionStatus = .granted
    var mailRunning = true
    var calendarAfterRequest: PermissionStatus = .granted
    var reminders: PermissionStatus = .granted
    var remindersAfterRequest: PermissionStatus = .granted
    var contacts: PermissionStatus = .granted
    var contactsAfterRequest: PermissionStatus = .granted
    var mailAfterAsk: PermissionStatus = .granted

    var calls: [String] {
        lock.withLock { log }
    }

    private func record(_ entry: String) {
        lock.withLock { log.append(entry) }
    }

    var probes: PermissionProbes {
        PermissionProbes(
            file: { [self] path in files[path] ?? .readable },
            calendar: { [self] in calendar },
            reminders: { [self] in reminders },
            contacts: { [self] in contacts },
            mailAutomation: { [self] ask in
                record("mailAutomation(ask: \(ask))")

                if ask {
                    mail = mailAfterAsk
                }

                return mail
            },
            mailRunning: { [self] in mailRunning },
            launchMail: { [self] in
                record("launchMail")
                mailRunning = true
            },
            requestCalendar: { [self] in
                record("requestCalendar")
                calendar = calendarAfterRequest
            },
            requestReminders: { [self] in
                record("requestReminders")
                reminders = remindersAfterRequest
            },
            requestContacts: { [self] in
                record("requestContacts")
                contacts = contactsAfterRequest
            }
        )
    }
}

final class PermissionsTests: XCTestCase {
    private func checker(_ system: FakeSystem, enabled: Set<String> = Config.defaultEnabledTools) -> PermissionChecker {
        var config = Config()
        config.enabledTools = enabled

        return PermissionChecker(config: ConfigStore(config: config), probes: system.probes, mailIndexPath: "/fake/Envelope Index", messagesPath: "/fake/chat.db")
    }

    private func item(_ items: [PermissionItem], _ kind: PermissionItem.Kind) -> PermissionItem {
        items.first { $0.kind == kind }!
    }

    func testEverythingGrantedMeansNoProblems() {
        let items = checker(FakeSystem(), enabled: Config.defaultEnabledTools.union(["mail_send", "contacts_lookup"])).check()

        XCTAssertEqual(items.count, 8)
        XCTAssertEqual(PermissionChecker.problemCount(items), 0)
        XCTAssertTrue(items.allSatisfy { $0.status == .granted })
        XCTAssertEqual(PermissionChecker.render(items).components(separatedBy: "✓").count - 1, 8)
    }

    func testDeniedFullDiskAccessIsAProblemThatNeedsSettingsNotAPrompt() {
        let system = FakeSystem()
        system.files["/fake/chat.db"] = .denied

        let checker = checker(system)
        let items = checker.check()
        let messages = item(items, .messagesDatabase)

        XCTAssertEqual(messages.status, .denied)
        XCTAssertEqual(messages.neededBy, ["messages_list_chats", "messages_recent"])
        XCTAssertTrue(messages.problem)
        XCTAssertFalse(messages.canPrompt)
        XCTAssertTrue(messages.needsSettings)
        XCTAssertEqual(PermissionChecker.problemCount(items), 1)
        XCTAssertEqual(checker.firstSettingsPane(items), .fullDiskAccess)
        XCTAssertTrue(PermissionChecker.render(items).contains("✗ Messages chats (Full Disk Access)"))
    }

    func testPermissionsNoEnabledToolNeedsAreNotProblems() {
        let system = FakeSystem()
        system.files["/fake/chat.db"] = .denied
        system.calendar = .denied

        let items = checker(system, enabled: ["mail_search"]).check()

        XCTAssertEqual(PermissionChecker.problemCount(items), 0)
        XCTAssertFalse(item(items, .messagesDatabase).needed)
        XCTAssertTrue(PermissionChecker.render(items).contains("No enabled tool needs this."))
        XCTAssertTrue(PermissionChecker.render(items).contains("– Messages chats"))
    }

    func testMissingDatabaseIsReportedAsUnavailableNotDenied() {
        let system = FakeSystem()
        system.files["/fake/Envelope Index"] = .missing

        let mail = item(checker(system).check(), .mailIndex)

        XCTAssertEqual(mail.status, .unavailable)
        XCTAssertTrue(mail.problem)
        XCTAssertTrue(mail.detail.contains("does not exist"))
    }

    func testCalendarNotAskedYetIsPromptedAndRecheckedAfterTheRequest() async {
        let system = FakeSystem()
        system.calendar = .notRequested
        system.calendarAfterRequest = .granted

        let checker = checker(system)
        let before = checker.check()

        XCTAssertTrue(item(before, .calendar).canPrompt)

        let after = await checker.requestMissing()

        XCTAssertEqual(system.calls.filter { $0 == "requestCalendar" }.count, 1)
        XCTAssertEqual(item(after, .calendar).status, .granted)
        XCTAssertEqual(PermissionChecker.problemCount(after), 0)
    }

    func testRefusedCalendarIsNeverPromptedAgainAndPointsToSettings() async {
        let system = FakeSystem()
        system.calendar = .denied

        let checker = checker(system)
        let after = await checker.requestMissing()

        XCTAssertFalse(system.calls.contains("requestCalendar"))
        XCTAssertTrue(item(after, .calendar).needsSettings)
        XCTAssertEqual(checker.firstSettingsPane(after), .calendars)
    }

    func testMailAutomationWithMailClosedLaunchesMailBeforeAsking() async {
        let system = FakeSystem()
        system.mailRunning = false
        system.mail = .unavailable
        system.mailAfterAsk = .granted

        let checker = checker(system, enabled: Config.defaultEnabledTools.union(["mail_send"]))
        let before = checker.check()

        XCTAssertEqual(item(before, .mailAutomation).status, .unavailable)
        XCTAssertTrue(item(before, .mailAutomation).canPrompt)
        XCTAssertFalse(system.calls.contains { $0.hasPrefix("mailAutomation") })

        let after = await checker.requestMissing()

        XCTAssertEqual(system.calls, ["launchMail", "mailAutomation(ask: true)", "mailAutomation(ask: false)"])
        XCTAssertEqual(item(after, .mailAutomation).status, .granted)
    }

    func testMailAutomationWithMailRunningAsksWithoutLaunching() async {
        let system = FakeSystem()
        system.mail = .notRequested

        let checker = checker(system, enabled: Config.defaultEnabledTools.union(["mail_send"]))
        _ = await checker.requestMissing()

        XCTAssertFalse(system.calls.contains("launchMail"))
        XCTAssertTrue(system.calls.contains("mailAutomation(ask: true)"))
    }

    func testRefusedMailAutomationIsNotPromptedAgain() async {
        let system = FakeSystem()
        system.mail = .denied

        let checker = checker(system, enabled: Config.defaultEnabledTools.union(["mail_send"]))
        let after = await checker.requestMissing()

        XCTAssertFalse(system.calls.contains("mailAutomation(ask: true)"))
        XCTAssertFalse(system.calls.contains("launchMail"))
        XCTAssertEqual(checker.firstSettingsPane(after), .automation)
    }

    func testNothingIsRequestedForToolsThatAreOff() async {
        let system = FakeSystem()
        system.calendar = .notRequested
        system.mail = .notRequested
        system.mailRunning = false

        _ = await checker(system, enabled: ["mail_search"]).requestMissing()

        XCTAssertFalse(system.calls.contains("requestCalendar"))
        XCTAssertFalse(system.calls.contains("launchMail"))
        XCTAssertFalse(system.calls.contains("mailAutomation(ask: true)"))
    }

    func testMailAutomationIsNotProbedWhileMailIsClosed() {
        let system = FakeSystem()
        system.mailRunning = false

        _ = checker(system, enabled: ["mail_send"]).check()

        XCTAssertTrue(system.calls.isEmpty)
    }

    func testSettingsPaneURLs() {
        XCTAssertEqual(SettingsPane.fullDiskAccess.url.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        XCTAssertEqual(SettingsPane.calendars.url.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        XCTAssertEqual(SettingsPane.automation.url.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    func testLiveFileProbeDistinguishesReadableDeniedAndMissing() throws {
        let directory = try temporaryDirectory()
        let readable = directory.appendingPathComponent("ok.db")
        let locked = directory.appendingPathComponent("locked.db")

        try Data("x".utf8).write(to: readable)
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }

        XCTAssertEqual(PermissionProbes.live.file(readable.path), .readable)
        XCTAssertEqual(PermissionProbes.live.file(directory.appendingPathComponent("nope.db").path), .missing)

        if geteuid() != 0 {
            XCTAssertEqual(PermissionProbes.live.file(locked.path), .denied)
        }
    }

    func testLiveCheckerOverRealFilesReportsPerFileStatus() throws {
        let directory = try temporaryDirectory()
        let mail = directory.appendingPathComponent("Envelope Index")

        try Data("x".utf8).write(to: mail)

        let checker = PermissionChecker(config: ConfigStore(config: Config()), probes: .live, mailIndexPath: mail.path, messagesPath: directory.appendingPathComponent("absent.db").path)
        let items = checker.check()

        XCTAssertEqual(item(items, .mailIndex).status, .granted)
        XCTAssertEqual(item(items, .messagesDatabase).status, .unavailable)
    }

    func testLiveCalendarStatusMatchesEventKit() {
        let expected: PermissionStatus

        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: expected = .granted
        case .notDetermined: expected = .notRequested
        default: expected = .denied
        }

        XCTAssertEqual(PermissionProbes.live.calendar(), expected)
    }

    func testLiveMailAutomationCheckWithoutAskingReturnsPromptly() {
        let started = Date()
        let status = PermissionProbes.live.mailAutomation(false)

        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue([PermissionStatus.granted, .denied, .notRequested, .unavailable].contains(status))
    }
}

final class RemindersPermissionTests: XCTestCase {
    private func checker(_ system: FakeSystem, enabled: Set<String>) -> PermissionChecker {
        var config = Config()
        config.enabledTools = enabled

        return PermissionChecker(config: ConfigStore(config: config), probes: system.probes, mailIndexPath: "/fake/Envelope Index", messagesPath: "/fake/chat.db")
    }

    private func reminders(_ items: [PermissionItem]) -> PermissionItem {
        items.first { $0.kind == .reminders }!
    }

    func testRemindersIsNotNeededWhileTheToolIsOff() {
        let system = FakeSystem()
        system.reminders = .notRequested

        let item = reminders(checker(system, enabled: ["mail_search"]).check())

        XCTAssertFalse(item.needed)
        XCTAssertFalse(item.problem)
    }

    func testNotAskedYetIsAPromptableProblemWhenTheToolIsOn() {
        let system = FakeSystem()
        system.reminders = .notRequested

        let item = reminders(checker(system, enabled: ["reminders_list"]).check())

        XCTAssertEqual(item.neededBy, ["reminders_list"])
        XCTAssertTrue(item.canPrompt)
        XCTAssertFalse(item.needsSettings)
    }

    func testRequestMissingShowsThePromptOnceAndReportsTheOutcome() async {
        let system = FakeSystem()
        system.reminders = .notRequested
        system.remindersAfterRequest = .granted

        let after = await checker(system, enabled: ["reminders_list"]).requestMissing()

        XCTAssertEqual(system.calls.filter { $0 == "requestReminders" }.count, 1)
        XCTAssertEqual(reminders(after).status, .granted)
    }

    func testRefusedRemindersPointsAtTheRemindersPaneAndNeverPromptsAgain() async {
        let system = FakeSystem()
        system.reminders = .denied

        let checker = checker(system, enabled: ["reminders_list"])
        let after = await checker.requestMissing()

        XCTAssertFalse(system.calls.contains("requestReminders"))
        XCTAssertTrue(reminders(after).needsSettings)
        XCTAssertEqual(checker.firstSettingsPane(after), .reminders)
        XCTAssertEqual(SettingsPane.reminders.url.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
    }

    func testNothingIsRequestedWhileTheToolIsOff() async {
        let system = FakeSystem()
        system.reminders = .notRequested

        _ = await checker(system, enabled: ["mail_search"]).requestMissing()

        XCTAssertFalse(system.calls.contains("requestReminders"))
    }

    func testLiveRemindersStatusMatchesEventKit() {
        let expected: PermissionStatus

        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: expected = .granted
        case .notDetermined: expected = .notRequested
        default: expected = .denied
        }

        XCTAssertEqual(PermissionProbes.live.reminders(), expected)
    }
}

final class ContactsPermissionTests: XCTestCase {
    private func checker(_ system: FakeSystem, enabled: Set<String>) -> PermissionChecker {
        var config = Config()
        config.enabledTools = enabled

        return PermissionChecker(config: ConfigStore(config: config), probes: system.probes, mailIndexPath: "/fake/Envelope Index", messagesPath: "/fake/chat.db")
    }

    private func contacts(_ items: [PermissionItem]) -> PermissionItem {
        items.first { $0.kind == .contacts }!
    }

    func testContactsIsNotNeededWhileTheToolIsOff() {
        let system = FakeSystem()
        system.contacts = .notRequested

        let item = contacts(checker(system, enabled: Config.defaultEnabledTools).check())

        XCTAssertFalse(item.needed)
        XCTAssertFalse(item.problem)
    }

    func testNotAskedYetIsAPromptableProblemWhenTheToolIsOn() {
        let system = FakeSystem()
        system.contacts = .notRequested

        let item = contacts(checker(system, enabled: ["contacts_lookup"]).check())

        XCTAssertEqual(item.neededBy, ["contacts_lookup"])
        XCTAssertTrue(item.problem)
        XCTAssertTrue(item.canPrompt)
        XCTAssertFalse(item.needsSettings)
    }

    func testRequestMissingShowsThePromptOnceAndReportsTheOutcome() async {
        let system = FakeSystem()
        system.contacts = .notRequested
        system.contactsAfterRequest = .granted

        let after = await checker(system, enabled: ["contacts_lookup"]).requestMissing()

        XCTAssertEqual(system.calls.filter { $0 == "requestContacts" }.count, 1)
        XCTAssertEqual(contacts(after).status, .granted)
    }

    func testRefusedContactsPointsAtTheContactsSettingsPaneAndNeverPromptsAgain() async {
        let system = FakeSystem()
        system.contacts = .denied

        let checker = checker(system, enabled: ["contacts_lookup"])
        let after = await checker.requestMissing()
        let item = contacts(after)

        XCTAssertFalse(system.calls.contains("requestContacts"))
        XCTAssertTrue(item.needsSettings)
        XCTAssertEqual(checker.firstSettingsPane(after), .contacts)
        XCTAssertEqual(SettingsPane.contacts.url.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")
    }

    func testDeclinedPromptLeavesAProblemForSettings() async {
        let system = FakeSystem()
        system.contacts = .notRequested
        system.contactsAfterRequest = .denied

        let after = await checker(system, enabled: ["contacts_lookup"]).requestMissing()

        XCTAssertEqual(contacts(after).status, .denied)
        XCTAssertTrue(contacts(after).needsSettings)
    }
}
