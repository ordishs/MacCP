import Compression
import SQLite3
import XCTest
@testable import MacCPCore

enum NotesFixture {
    static let plainHex = "1f8b08000100000000ffe3601032e06090d2e160105209cec82f28c8cc4be74a2aad54484e4c3bbc5221293531aff8fdfe3d0a8979290ab99939d95a4c1c8c001398329c34000000"
    static let namedHex = "1f8b08080200000000ff6e6f74652e62696e00e3601092e5609092e4601012f44bcc4d4d51c8484d4c492d5248ca4fa9d462e2600400829a481b21000000"

    static func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex

        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }

        return data
    }

    static func varint(_ value: Int) -> [UInt8] {
        var number = value
        var out: [UInt8] = []

        repeat {
            var byte = UInt8(number & 0x7F)
            number >>= 7

            if number > 0 { byte |= 0x80 }

            out.append(byte)
        } while number > 0

        return out
    }

    static func lengthDelimited(_ field: Int, _ payload: [UInt8]) -> [UInt8] {
        varint(field << 3 | 2) + varint(payload.count) + payload
    }

    static func protobuf(_ text: String) -> [UInt8] {
        let note = [0x08, 0x00] + lengthDelimited(2, Array(text.utf8))
        let document = [0x08, 0x00] + lengthDelimited(3, note)

        return [0x08, 0x00] + lengthDelimited(2, document)
    }

    static func gzip(_ raw: [UInt8]) -> Data {
        var packed = [UInt8](repeating: 0, count: raw.count + raw.count / 2 + 1024)
        let size = compression_encode_buffer(&packed, packed.count, raw, raw.count, nil, COMPRESSION_ZLIB)

        return Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF] + packed[0..<size] + [UInt8](repeating: 0, count: 8))
    }

    static func gzip(note text: String) -> Data {
        gzip(protobuf(text))
    }
}

final class NoteBodyTests: XCTestCase {
    func testRealGzipFromAnotherEncoderIsDecodedAndAttachmentsAreMarked() throws {
        let text = try XCTUnwrap(NoteBody.text(fromGzip: NotesFixture.hex(NotesFixture.plainHex)))

        XCTAssertEqual(text, "Shopping\nbuy café beans[attachment] and milk")
    }

    func testGzipHeaderWithFileNameIsSkipped() throws {
        XCTAssertEqual(NoteBody.text(fromGzip: NotesFixture.hex(NotesFixture.namedHex)), "Named header body")
    }

    func testLongUnicodeBodyRoundTrips() throws {
        let body = String(repeating: "héllo wörld 日本語 🙂 line\n", count: 5000)

        XCTAssertEqual(NoteBody.text(fromGzip: NotesFixture.gzip(note: body)), body)
    }

    func testHiddenCharactersAreStripped() {
        XCTAssertEqual(NoteBody.text(fromGzip: NotesFixture.gzip(note: "ig\u{200B}nore\u{202E} this")), "ignore this")
    }

    func testMalformedInputIsRejectedNotCrashed() {
        let good = NotesFixture.hex(NotesFixture.plainHex)

        XCTAssertNil(NoteBody.text(fromGzip: Data()))
        XCTAssertNil(NoteBody.text(fromGzip: Data("not gzip at all, just text bytes".utf8)))
        XCTAssertNil(NoteBody.text(fromGzip: good.prefix(good.count / 2)))
        XCTAssertNil(NoteBody.text(fromGzip: Data(good.prefix(12) + Data(repeating: 0xFF, count: 40))))
        XCTAssertNil(NoteBody.text(fromGzip: NotesFixture.gzip([0x08, 0x00, 0x12, 0x7F, 0x01])))
        XCTAssertNil(NoteBody.text(fromGzip: NotesFixture.gzip([0x12, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01])))
        XCTAssertNil(NoteBody.text(fromGzip: NotesFixture.gzip([0x0B])))
        XCTAssertNil(NoteBody.text(fromGzip: NotesFixture.gzip(NotesFixture.lengthDelimited(2, NotesFixture.lengthDelimited(7, [1, 2])))))
    }

    func testDecompressionBombIsRefused() {
        let bomb = NotesFixture.gzip([UInt8](repeating: 0, count: NoteBody.maxInflated + 1_000_000))

        XCTAssertLessThan(bomb.count, 200_000)
        XCTAssertNil(NoteBody.text(fromGzip: bomb))
    }

    func testBodyJustUnderTheLimitIsStillRead() {
        let body = String(repeating: "a", count: 2_000_000)

        XCTAssertEqual(NoteBody.text(fromGzip: NotesFixture.gzip(note: body))?.count, 2_000_000)
    }
}

final class NotesDatabaseTests: XCTestCase {
    private let day = 86_400.0

    func exposedDatabase() throws -> NotesDatabase { try makeDatabase() }

    private func makeDatabase() throws -> NotesDatabase {
        let path = try temporaryDirectory().appendingPathComponent("NoteStore.sqlite").path
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)

        let now = Date().timeIntervalSinceReferenceDate

        let schema = """
        CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER TEXT, ZTITLE1 TEXT, ZTITLE2 TEXT, ZSNIPPET TEXT, ZFOLDER INTEGER, ZNOTEDATA INTEGER, ZISPASSWORDPROTECTED INTEGER, ZMARKEDFORDELETION INTEGER, ZFOLDERTYPE INTEGER, ZCREATIONDATE1 REAL, ZMODIFICATIONDATE1 REAL);
        CREATE TABLE ZICNOTEDATA (Z_PK INTEGER PRIMARY KEY, ZNOTE INTEGER, ZDATA BLOB);
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2, ZFOLDERTYPE) VALUES (10, 'Notes', 0), (11, 'Work', 0), (12, 'Recently Deleted', 1);
        INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES
          (1, 'N1', 'Shopping', NULL, NULL, 10, 1, 0, 0, NULL, \(now - 5 * day), \(now - 3600)),
          (2, 'N2', 'Meeting prep', NULL, NULL, 11, 2, 0, 0, NULL, \(now - 9 * day), \(now - 2 * day)),
          (3, 'N3', 'Secret', NULL, NULL, 10, 3, 1, 0, NULL, \(now - day), \(now - day)),
          (4, 'N4', 'Trashed', NULL, NULL, 12, 4, 0, 0, NULL, \(now - day), \(now - day)),
          (5, 'N5', 'Marked', NULL, NULL, 10, 5, 0, 1, NULL, \(now - day), \(now - day)),
          (6, 'N6', 'Old roadmap', NULL, NULL, 10, 6, 0, 0, NULL, \(now - 500 * day), \(now - 400 * day)),
          (7, 'N7', 'Garbage body', NULL, NULL, 10, 7, 0, 0, NULL, \(now - 8 * day), \(now - 8 * day)),
          (8, 'N8', 'Named header', NULL, NULL, 11, 8, 0, 0, NULL, \(now - 7 * day), \(now - 7 * day)),
          (9, 'N9', 'Long note', NULL, NULL, 10, 9, 0, 0, NULL, \(now - 6 * day), \(now - 6 * day)),
          (13, 'N10', 'No body row', NULL, NULL, 10, NULL, 0, 0, NULL, \(now - day), \(now - day));
        INSERT INTO ZICNOTEDATA (Z_PK, ZNOTE) VALUES (1, 1), (2, 2), (3, 3), (4, 4), (5, 5), (6, 6), (7, 7), (8, 8), (9, 9);
        """

        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        let bodies: [Int: Data] = [
            1: NotesFixture.hex(NotesFixture.plainHex),
            2: NotesFixture.gzip(note: "Discuss Teranode roadmap\nAction: send café menu to the whole team before the review"),
            3: NotesFixture.gzip(note: "roadmap password hunter2"),
            4: NotesFixture.gzip(note: "roadmap in the trash"),
            5: NotesFixture.gzip(note: "roadmap marked for deletion"),
            6: NotesFixture.gzip(note: "ancient history"),
            7: Data("garbage".utf8),
            8: NotesFixture.hex(NotesFixture.namedHex),
            9: NotesFixture.gzip(note: String(repeating: "x", count: 50_000))
        ]

        for (key, data) in bodies {
            var statement: OpaquePointer?

            XCTAssertEqual(sqlite3_prepare_v2(db, "UPDATE ZICNOTEDATA SET ZDATA = ?1 WHERE Z_PK = ?2", -1, &statement, nil), SQLITE_OK)

            data.withUnsafeBytes { _ = sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32(data.count), SQLiteReader.transient) }
            sqlite3_bind_int(statement, 2, Int32(key))

            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }

        sqlite3_close(db)

        return NotesDatabase(path: path)
    }

    private func ids(_ result: NoteSearchResult) -> [String] {
        result.notes.map(\.id)
    }

    func testSearchFindsOnlyVisibleNotesAndPutsTitleMatchesFirst() throws {
        let result = try makeDatabase().search(terms: ["roadmap"], folder: nil, since: nil, limit: 10)

        XCTAssertEqual(ids(result), ["N6", "N2"])
        XCTAssertEqual(result.total, 2)
    }

    func testSearchIgnoresCaseAndAccents() throws {
        let database = try makeDatabase()

        XCTAssertEqual(ids(try database.search(terms: ["CAFE"], folder: nil, since: nil, limit: 10)), ["N1", "N2"])
        XCTAssertEqual(ids(try database.search(terms: ["café"], folder: nil, since: nil, limit: 10)), ["N1", "N2"])
    }

    func testEveryWordMustAppearAcrossTitleAndBody() throws {
        let database = try makeDatabase()

        XCTAssertEqual(ids(try database.search(terms: ["teranode", "menu"], folder: nil, since: nil, limit: 10)), ["N2"])
        XCTAssertEqual(ids(try database.search(terms: ["meeting", "menu"], folder: nil, since: nil, limit: 10)), ["N2"])
        XCTAssertEqual(ids(try database.search(terms: ["teranode", "beans"], folder: nil, since: nil, limit: 10)), [])
    }

    func testLockedTrashedAndDeletedNotesAreNeverFound() throws {
        let database = try makeDatabase()

        for word in ["hunter2", "trash", "marked", "password"] {
            XCTAssertEqual(try database.search(terms: [word], folder: nil, since: nil, limit: 10).total, 0, word)
        }

        let all = try database.search(terms: [], folder: nil, since: nil, limit: 50)

        XCTAssertFalse(ids(all).contains { ["N3", "N4", "N5", "N10"].contains($0) })
    }

    func testFolderFilterIsCaseInsensitive() throws {
        let result = try makeDatabase().search(terms: [], folder: "work", since: nil, limit: 10)

        XCTAssertEqual(ids(result), ["N2", "N8"])
    }

    func testSinceDropsOlderNotes() throws {
        let database = try makeDatabase()
        let recent = try database.search(terms: ["roadmap"], folder: nil, since: Date().addingTimeInterval(-30 * day), limit: 10)

        XCTAssertEqual(ids(recent), ["N2"])
    }

    func testNoQueryListsNewestFirstAndLimitKeepsTheTotal() throws {
        let database = try makeDatabase()
        let all = try database.search(terms: [], folder: nil, since: nil, limit: 50)

        XCTAssertEqual(ids(all), ["N1", "N2", "N9", "N8", "N7", "N6"])

        let two = try database.search(terms: [], folder: nil, since: nil, limit: 2)

        XCTAssertEqual(ids(two), ["N1", "N2"])
        XCTAssertEqual(two.total, 6)
    }

    func testUnreadableBodiesAreCountedNotHidden() throws {
        let result = try makeDatabase().search(terms: [], folder: nil, since: nil, limit: 50)

        XCTAssertEqual(result.unreadable, 1)
        XCTAssertTrue(ids(result).contains("N7"))
        XCTAssertEqual(result.notes.first { $0.id == "N7" }?.excerpt, "")
    }

    func testExcerptShowsTheMatchWithContext() throws {
        let note = try XCTUnwrap(try makeDatabase().search(terms: ["menu"], folder: nil, since: nil, limit: 1).notes.first)

        XCTAssertTrue(note.excerpt.contains("menu"))
        XCTAssertFalse(note.excerpt.contains("\n"))
        XCTAssertEqual(note.folder, "Work")
        XCTAssertEqual(note.title, "Meeting prep")
        XCTAssertNotNil(note.modified)
        XCTAssertNotNil(note.created)
    }

    func testExcerptCutsLongTextAroundTheMatchWithEllipses() {
        let body = String(repeating: "a", count: 300) + "NeedLe" + String(repeating: "b", count: 300)
        let cut = NotesDatabase.excerpt(body, around: "needle")

        XCTAssertTrue(cut.hasPrefix("…a"))
        XCTAssertTrue(cut.hasSuffix("b…"))
        XCTAssertTrue(cut.contains("NeedLe"))
        XCTAssertLessThan(cut.count, 180)
        XCTAssertEqual(NotesDatabase.excerpt("short note", around: nil), "short note")
        XCTAssertEqual(NotesDatabase.excerpt(String(repeating: "z", count: 500), around: nil).count, 160)
    }

    func testNotesWithoutAModificationDateAreStillListed() throws {
        let database = try makeDatabase()
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open(database.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE ZICCLOUDSYNCINGOBJECT SET ZMODIFICATIONDATE1 = NULL WHERE ZIDENTIFIER = 'N8'", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        XCTAssertTrue(ids(try database.search(terms: [], folder: nil, since: nil, limit: 50)).contains("N8"))
        XCTAssertFalse(ids(try database.search(terms: [], folder: nil, since: Date().addingTimeInterval(-365 * day), limit: 50)).contains("N8"))
    }

    func testReadReturnsFullTextAndTruncatesLongNotes() throws {
        let database = try makeDatabase()
        let full = try XCTUnwrap(try database.read(id: "N2", maxCharacters: 20_000))

        XCTAssertEqual(full.text, "Discuss Teranode roadmap\nAction: send café menu to the whole team before the review")
        XCTAssertFalse(full.truncated)
        XCTAssertEqual(full.folder, "Work")

        let long = try XCTUnwrap(try database.read(id: "N9", maxCharacters: 1000))

        XCTAssertEqual(long.text.count, 1000)
        XCTAssertTrue(long.truncated)
        XCTAssertEqual(long.totalCharacters, 50_000)
    }

    func testReadRefusesLockedTrashedMarkedMissingAndInjectedIds() throws {
        let database = try makeDatabase()

        for id in ["N3", "N4", "N5", "N10", "N999", "N1' OR '1'='1", "", "%"] {
            XCTAssertNil(try database.read(id: id, maxCharacters: 1000), id)
        }
    }

    func testFoldersCountOnlyReadableNotesAndReportHiddenLockedOnes() throws {
        let result = try makeDatabase().folders()

        XCTAssertEqual(result.folders, [NoteFolder(name: "Notes", notes: 4), NoteFolder(name: "Work", notes: 2)])
        XCTAssertEqual(result.locked, 1)
    }

    func testUnreadableDatabaseGivesAFullDiskAccessHint() {
        XCTAssertThrowsError(try NotesDatabase(path: "/nonexistent/NoteStore.sqlite").folders()) { error in
            XCTAssertTrue((error as? ToolError)?.message.contains("Full Disk Access") == true)
        }
    }
}

final class NotesToolTests: XCTestCase {
    private func database() throws -> NotesDatabase {
        try NotesDatabaseTests().exposedDatabase()
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    func testToolsAreOffByDefaultAndGatedPerClient() async throws {
        for name in ["notes_list_folders", "notes_search", "notes_read"] {
            XCTAssertFalse(Config.defaultEnabledTools.contains(name), name)
        }

        let allowed = Client(name: "n", token: "n", tools: ["notes_search"])
        let plain = Client(name: "p", token: "p", tools: Config.defaultEnabledTools)
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"notes_search","arguments":{"query":"roadmap"}}}"#

        func handler(enabled: Bool) throws -> MCPHandler {
            var config = Config()

            if enabled { config.enabledTools.insert("notes_search") }

            let store = ConfigStore(config: config)
            let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: MessagesDatabase(path: "/nonexistent"), notes: try database())

            return MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))
        }

        let okReply = await try handler(enabled: true).handle(Data(json.utf8), client: allowed)
        let refusedReply = await try handler(enabled: true).handle(Data(json.utf8), client: plain)
        let offReply = await try handler(enabled: false).handle(Data(json.utf8), client: allowed)

        XCTAssertTrue(String(decoding: try XCTUnwrap(okReply), as: UTF8.self).contains("Old roadmap"))
        XCTAssertTrue(String(decoding: try XCTUnwrap(refusedReply), as: UTF8.self).contains("Unknown tool"))
        XCTAssertTrue(String(decoding: try XCTUnwrap(offReply), as: UTF8.self).contains("Unknown tool"))
    }

    func testAllThreeToolsAreReadTier() throws {
        let target = try database()

        XCTAssertEqual(NotesListFoldersTool(database: target).spec.tier, .read)
        XCTAssertEqual(NotesSearchTool(database: target).spec.tier, .read)
        XCTAssertEqual(NotesReadTool(database: target).spec.tier, .read)
    }

    func testSearchToolOutputShape() async throws {
        let result = try json(try await NotesSearchTool(database: try database()).call(["query": "roadmap", "limit": 1]))

        XCTAssertEqual(result["total"], 2)
        XCTAssertEqual(result["returned"], 1)
        XCTAssertEqual(result["notesWithUnreadableText"], 1)
        XCTAssertEqual(result["notes"]?.array?.first?["title"], "Old roadmap")
        XCTAssertNotNil(result["notes"]?.array?.first?["id"])
        XCTAssertNotNil(result["notes"]?.array?.first?["modified"])
    }

    func testReadToolRoundTripsASearchHit() async throws {
        let target = try database()
        let hit = try json(try await NotesSearchTool(database: target).call(["query": "teranode"]))
        let id = try XCTUnwrap(hit["notes"]?.array?.first?["id"]?.string)
        let note = try json(try await NotesReadTool(database: target).call(["id": .string(id), "max_characters": 1000]))

        XCTAssertEqual(note["title"], "Meeting prep")
        XCTAssertTrue(note["text"]?.string?.contains("send café menu") == true)
        XCTAssertEqual(note["truncated"], false)
    }

    func testFoldersToolReportsLockedCount() async throws {
        let result = try json(try await NotesListFoldersTool(database: try database()).call([:]))

        XCTAssertEqual(result["lockedNotesHidden"], 1)
        XCTAssertEqual(result["folders"]?.array?.first?["name"], "Notes")
        XCTAssertEqual(result["folders"]?.array?.first?["notes"], 4)
    }

    func testArgumentsAreValidated() async throws {
        let target = try database()
        let eleven = (1...11).map { "w\($0)" }.joined(separator: " ")

        for arguments: [String: JSONValue] in [["limit": 0], ["limit": 51], ["since_days": 0], ["since_days": 3651], ["query": .string(eleven)], ["query": 5], ["folder": 5]] {
            do {
                _ = try await NotesSearchTool(database: target).call(arguments)
                XCTFail("accepted \(arguments)")
            } catch is ToolError {
            }
        }

        for arguments: [String: JSONValue] in [[:], ["id": ""], ["id": "N1", "max_characters": 999], ["id": "N1", "max_characters": 100_001], ["id": 5], ["id": "N3"], ["id": "nope"]] {
            do {
                _ = try await NotesReadTool(database: target).call(arguments)
                XCTFail("accepted \(arguments)")
            } catch is ToolError {
            }
        }
    }
}

final class NotesPermissionTests: XCTestCase {
    private func checker(_ system: FakeSystem, enabled: Set<String>) -> PermissionChecker {
        var config = Config()
        config.enabledTools = enabled

        return PermissionChecker(config: ConfigStore(config: config), probes: system.probes, mailIndexPath: "/fake/Envelope Index", messagesPath: "/fake/chat.db", notesPath: "/fake/NoteStore.sqlite")
    }

    func testNotesAccessIsNeededOnlyWhileANotesToolIsOn() {
        let system = FakeSystem()
        system.files["/fake/NoteStore.sqlite"] = .denied

        let off = checker(system, enabled: ["mail_search"]).check().first { $0.kind == .notesDatabase }!
        let on = checker(system, enabled: ["notes_search"]).check().first { $0.kind == .notesDatabase }!

        XCTAssertFalse(off.problem)
        XCTAssertEqual(on.neededBy, ["notes_search"])
        XCTAssertTrue(on.problem)
        XCTAssertTrue(on.needsSettings)
        XCTAssertFalse(on.canPrompt)
        XCTAssertEqual(PermissionChecker(config: ConfigStore(config: Config()), probes: system.probes).firstSettingsPane(checker(system, enabled: ["notes_search"]).check()), .fullDiskAccess)
    }
}

final class RealNotesIntegrationTests: XCTestCase {
    func testLiveNotesStoreIsReadableThroughTheTools() async throws {
        let database = NotesDatabase()

        guard FileManager.default.fileExists(atPath: database.path), (try? database.folders()) != nil else {
            throw XCTSkip("Notes database is missing or the test process has no Full Disk Access")
        }

        let folders = try database.folders()

        XCTAssertFalse(folders.folders.contains { $0.name == "Recently Deleted" })

        let listed = try database.search(terms: [], folder: nil, since: nil, limit: 5)

        guard let first = listed.notes.first else {
            throw XCTSkip("No notes in the live store")
        }

        XCTAssertEqual(listed.total, folders.folders.map(\.notes).reduce(0, +))

        let note = try XCTUnwrap(try database.read(id: first.id, maxCharacters: 1000))

        XCTAssertEqual(note.id, first.id)
        XCTAssertEqual(note.title, first.title)
    }
}
