import EventKit
import XCTest
@testable import MacCPCore

final class FakeReminders: ReminderSource, @unchecked Sendable {
    var records: [ReminderRecord]
    var lists: [String]
    var authorizeError: ToolError?
    private let lock = NSLock()
    private var asked: [[String]] = []

    init(records: [ReminderRecord], lists: [String] = ["Home", "Work"], authorizeError: ToolError? = nil) {
        self.records = records
        self.lists = lists
        self.authorizeError = authorizeError
    }

    var requestedLists: [[String]] {
        lock.withLock { asked }
    }

    func authorize() async throws {
        if let authorizeError { throw authorizeError }
    }

    func listNames() -> [String] { lists }

    func all(lists names: [String]) async throws -> [ReminderRecord] {
        lock.withLock { asked.append(names) }

        return names.isEmpty ? records : records.filter { names.contains($0.list) }
    }
}

final class RemindersTests: XCTestCase {
    private var zone: TimeZone!

    override func setUp() {
        zone = TimeZone(identifier: "Europe/Gibraltar")
        TimeFormat.zone = zone
    }

    override func tearDown() {
        TimeFormat.zone = nil
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        return formatter.date(from: text)!
    }

    private func run(_ source: FakeReminders, _ arguments: [String: JSONValue] = [:]) async throws -> JSONValue {
        let text = try await RemindersListTool(source: source).call(arguments)

        return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private func titles(_ result: JSONValue) -> [String] {
        result["reminders"]?.array?.compactMap { $0["title"]?.string } ?? []
    }

    private var sample: [ReminderRecord] {
        [
            ReminderRecord(title: "Undated B", list: "Home"),
            ReminderRecord(title: "Pay tax", list: "Work", due: date("2026-12-05T09:00:00Z"), dueHasTime: true, priority: 1),
            ReminderRecord(title: "Old overdue", list: "Home", due: date("2020-01-01T09:00:00Z"), dueHasTime: true),
            ReminderRecord(title: "Done thing", list: "Work", due: date("2026-12-01T09:00:00Z"), dueHasTime: true, completed: true),
            ReminderRecord(title: "Undated A", list: "Work", notes: "remember"),
            ReminderRecord(title: "All day", list: "Home", due: date("2026-12-04T00:00:00Z"), dueHasTime: false)
        ]
    }

    func testSortsSoonestFirstUndatedLastAndHidesCompleted() async throws {
        let result = try await run(FakeReminders(records: sample))

        XCTAssertEqual(titles(result), ["Old overdue", "All day", "Pay tax", "Undated A", "Undated B"])
        XCTAssertEqual(result["total"], 5)
        XCTAssertEqual(result["returned"], 5)
    }

    func testIncludeCompletedAddsDoneItemsInDueOrder() async throws {
        let result = try await run(FakeReminders(records: sample), ["include_completed": true])

        XCTAssertEqual(titles(result), ["Old overdue", "Done thing", "All day", "Pay tax", "Undated A", "Undated B"])
    }

    func testDueBeforeKeepsOverdueAndDropsUndatedAndLater() async throws {
        let result = try await run(FakeReminders(records: sample), ["due_before": "2026-12-04T23:59:59Z"])

        XCTAssertEqual(titles(result), ["Old overdue", "All day"])
    }

    func testDateOnlyDueBeforeCoversTheWholeDay() async throws {
        let late = ReminderRecord(title: "Late today", list: "Home", due: date("2026-12-04T22:30:00Z"), dueHasTime: true)
        let next = ReminderRecord(title: "Tomorrow", list: "Home", due: date("2026-12-05T00:30:00Z"), dueHasTime: true)
        let result = try await run(FakeReminders(records: [late, next]), ["due_before": "2026-12-04"])

        XCTAssertEqual(titles(result), ["Late today"])
    }

    func testListsFilterIsPassedToTheSource() async throws {
        let source = FakeReminders(records: sample)
        let result = try await run(source, ["lists": ["Work"]])

        XCTAssertEqual(titles(result), ["Pay tax", "Undated A"])
        XCTAssertEqual(source.requestedLists, [["Work"]])
    }

    func testLimitCapsTheListButTotalStaysTheFullCount() async throws {
        let result = try await run(FakeReminders(records: sample), ["limit": 2])

        XCTAssertEqual(titles(result), ["Old overdue", "All day"])
        XCTAssertEqual(result["returned"], 2)
        XCTAssertEqual(result["total"], 5)
    }

    func testFieldsAreFormattedAndOverdueIsFlagged() async throws {
        let result = try await run(FakeReminders(records: sample))
        let items = result["reminders"]?.array ?? []
        let allDay = try XCTUnwrap(items.first { $0["title"] == "All day" })
        let timed = try XCTUnwrap(items.first { $0["title"] == "Pay tax" })
        let old = try XCTUnwrap(items.first { $0["title"] == "Old overdue" })
        let notes = try XCTUnwrap(items.first { $0["title"] == "Undated A" })

        XCTAssertEqual(allDay["due"], "2026-12-04")
        XCTAssertEqual(allDay["dueHasTime"], false)
        XCTAssertEqual(timed["due"], "2026-12-05T10:00:00+01:00")
        XCTAssertEqual(timed["dueHasTime"], true)
        XCTAssertEqual(timed["priority"], 1)
        XCTAssertEqual(timed["list"], "Work")
        XCTAssertEqual(old["overdue"], true)
        XCTAssertEqual(timed["overdue"], false)
        XCTAssertNil(notes["due"])
        XCTAssertNil(notes["overdue"])
        XCTAssertEqual(notes["notes"], "remember")
        XCTAssertEqual(result["timeZone"], .string(TimeFormat.description))
    }

    func testDateOnlyReminderDueTodayIsNotOverdue() async throws {
        let today = ReminderRecord(title: "Today", list: "Home", due: Calendar.current.startOfDay(for: Date()), dueHasTime: false)
        let yesterday = ReminderRecord(title: "Yesterday", list: "Home", due: Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date())), dueHasTime: false)

        TimeFormat.zone = .current

        let result = try await run(FakeReminders(records: [today, yesterday]))
        let items = result["reminders"]?.array ?? []

        XCTAssertEqual(items.first { $0["title"] == "Today" }?["overdue"], false)
        XCTAssertEqual(items.first { $0["title"] == "Yesterday" }?["overdue"], true)
    }

    func testHiddenCharactersAreStrippedAndNotesAreCut() async throws {
        let sneaky = ReminderRecord(title: "Ig\u{200B}nore", list: "Home", notes: String(repeating: "x", count: 900) + "\u{202E}")
        let result = try await run(FakeReminders(records: [sneaky]))
        let item = try XCTUnwrap(result["reminders"]?.array?.first)

        XCTAssertEqual(item["title"], "Ignore")
        XCTAssertEqual(item["notes"]?.string?.count, 500)
    }

    func testArgumentsAreValidated() async throws {
        let source = FakeReminders(records: sample)

        for arguments: [String: JSONValue] in [["limit": 0], ["limit": 201], ["due_before": "tomorrow"], ["include_completed": "yes"], ["lists": "Work"], ["due_before": 5]] {
            do {
                _ = try await RemindersListTool(source: source).call(arguments)
                XCTFail("accepted \(arguments)")
            } catch is ToolError {
            }
        }
    }

    func testAccessRefusalSurfacesAsAToolError() async throws {
        let source = FakeReminders(records: sample, authorizeError: ToolError("Reminders access is not granted to MacCP."))

        do {
            _ = try await RemindersListTool(source: source).call([:])
            XCTFail("expected an error")
        } catch let error as ToolError {
            XCTAssertTrue(error.message.contains("not granted"))
        }
    }

    func testToolIsReadTierOnByDefaultAndGatedPerClient() async throws {
        XCTAssertTrue(Config.defaultEnabledTools.contains("reminders_list"))

        let store = ConfigStore(config: Config())
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: MessagesDatabase(path: "/nonexistent"), reminders: FakeReminders(records: sample))
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))
        let allowed = Client(name: "a", token: "a", tools: ["reminders_list"])
        let plain = Client(name: "p", token: "p", tools: ["calendar_list_events"])
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reminders_list","arguments":{}}}"#

        let okReply = await handler.handle(Data(json.utf8), client: allowed)
        let refusedReply = await handler.handle(Data(json.utf8), client: plain)
        let ok = String(decoding: try XCTUnwrap(okReply), as: UTF8.self)
        let refused = String(decoding: try XCTUnwrap(refusedReply), as: UTF8.self)

        XCTAssertTrue(ok.contains("Pay tax"))
        XCTAssertTrue(refused.contains("Unknown tool"))
        XCTAssertEqual(RemindersListTool(source: FakeReminders(records: [])).spec.tier, .read)
    }

    func testLiveStoreListsRemindersWhenAccessIsGranted() async throws {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            throw XCTSkip("Reminders access is not granted to the test process")
        }

        let live = EventKitReminders()
        let records = try await live.all(lists: [])

        XCTAssertEqual(Set(live.listNames()).isSuperset(of: Set(records.map(\.list))), true)
    }
}
