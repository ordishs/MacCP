import Foundation
import SQLite3
@testable import MacCPCore

struct MailFixture {
    let root: URL
    let database: MailDatabase
    let accountA = "AAAAAAAA-0000-0000-0000-000000000001"
    let accountB = "BBBBBBBB-0000-0000-0000-000000000002"

    static func emlx(_ message: String) -> Data {
        let body = Data(message.utf8)
        var data = Data("\(body.count)\n".utf8)
        data.append(body)
        data.append(Data("\n<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict/></plist>\n".utf8))

        return data
    }

    static let multipart = """
    From: Acme Billing <billing@acme.com>\r
    To: me@example.com\r
    Subject: Invoice 42\r
    Content-Type: multipart/mixed; boundary="outer"\r
    \r
    --outer\r
    Content-Type: multipart/alternative; boundary="inner"\r
    \r
    --inner\r
    Content-Type: text/plain; charset=utf-8\r
    Content-Transfer-Encoding: quoted-printable\r
    \r
    Please pay invoice 42 by Friday. Caf=C3=A9 total =E2=82=AC120. This line is soft=\r
    wrapped.\r
    --inner\r
    Content-Type: text/html; charset=utf-8\r
    \r
    <html><body><p>HTML version should lose to plain</p></body></html>\r
    --inner--\r
    --outer\r
    Content-Type: application/pdf; name="=?UTF-8?B?RmFjdHVyYS5wZGY=?="\r
    Content-Disposition: attachment; filename="=?UTF-8?B?RmFjdHVyYS5wZGY=?="\r
    Content-Transfer-Encoding: base64\r
    \r
    JVBERi0xLjQK\r
    --outer--\r

    """

    static var htmlOnly: String {
        let html = "<html><head><style>body{color:red}</style></head><body><p>Lunch at Caf\u{E9} <b>noon</b> &amp; beyond</p><p>See you<br>there!</p></body></html>"
        let encoded = html.data(using: .isoLatin1)!.base64EncodedString()

        return "From: bob@example.com\r\nSubject: Lunch\r\nContent-Type: text/html; charset=iso-8859-1\r\nContent-Transfer-Encoding: base64\r\n\r\n\(encoded)\r\n"
    }

    init() throws {
        root = try temporaryDirectory()

        let path = root.appendingPathComponent("Envelope Index").path
        var db: OpaquePointer?

        guard sqlite3_open(path, &db) == SQLITE_OK else { throw ToolError("fixture db") }

        let now = Int(Date().timeIntervalSince1970)

        let sql = """
        CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, subject TEXT NOT NULL);
        CREATE TABLE addresses (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, address TEXT NOT NULL, comment TEXT NOT NULL);
        CREATE TABLE summaries (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, summary TEXT NOT NULL);
        CREATE TABLE mailboxes (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL, total_count INTEGER NOT NULL DEFAULT 0, unread_count INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE messages (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, sender INTEGER, subject_prefix TEXT, subject INTEGER NOT NULL, summary INTEGER, date_received INTEGER, mailbox INTEGER NOT NULL, read INTEGER NOT NULL DEFAULT 0, flagged INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE recipients (ROWID INTEGER PRIMARY KEY, message INTEGER NOT NULL, address INTEGER NOT NULL, type INTEGER, position INTEGER);

        INSERT INTO mailboxes (ROWID, url, total_count, unread_count) VALUES
          (1, 'imap://\(accountA)/INBOX', 5, 2),
          (2, 'imap://\(accountA)/%5BGmail%5D/Spam', 1, 1),
          (3, 'imap://\(accountA)/Archive', 1, 0),
          (4, 'imap://\(accountB)/INBOX', 1, 1),
          (5, 'imap://\(accountA)/Trash', 1, 0);

        INSERT INTO addresses (ROWID, address, comment) VALUES
          (1, 'billing@acme.com', 'Acme Billing'),
          (2, 'bob@example.com', ''),
          (3, 'spam@junk.biz', 'Prize Desk'),
          (4, 'me@example.com', 'Me'),
          (5, 'cc@example.com', '');

        INSERT INTO subjects (ROWID, subject) VALUES
          (1, 'Invoice 42'), (2, 'Lunch'), (3, 'Old invoice'), (4, 'WIN money'), (5, 'Hello from B'),
          (6, 'Deleted thing'), (7, 'Trashed invoice'), (8, '100%_off sale'), (9, 'Zero' || char(8203) || 'Width' || char(8238) || 'Mark');

        INSERT INTO summaries (ROWID, summary) VALUES
          (1, 'Please pay invoice 42 by Friday'), (2, 'Lunch at noon?'), (3, 'You won a prize');

        INSERT INTO messages (ROWID, sender, subject_prefix, subject, summary, date_received, mailbox, read, flagged, deleted) VALUES
          (1000, 1, '', 1, 1, \(now - 3600), 1, 0, 1, 0),
          (1001, 2, 'Re: ', 2, 2, \(now - 7200), 1, 1, 0, 0),
          (1002, 1, '', 3, NULL, \(now - 100 * 86400), 3, 1, 0, 0),
          (1003, 3, '', 4, 3, \(now - 3600), 2, 0, 0, 0),
          (1004, 2, '', 5, NULL, \(now - 1800), 4, 0, 0, 0),
          (1005, 2, '', 6, NULL, \(now - 600), 1, 0, 0, 1),
          (1006, 1, '', 7, NULL, \(now - 600), 5, 1, 0, 0),
          (1007, 2, '', 8, NULL, \(now - 9000), 1, 1, 0, 0),
          (1008, 2, '', 9, NULL, \(now - 9500), 1, 1, 0, 0);

        INSERT INTO recipients (ROWID, message, address, type, position) VALUES
          (1, 1000, 4, 0, 0), (2, 1000, 5, 1, 1);
        """

        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw ToolError("fixture schema: \(String(cString: sqlite3_errmsg(db)))")
        }

        sqlite3_close(db)

        let accountsPath = root.appendingPathComponent("Accounts4.sqlite").path
        var accounts: OpaquePointer?

        guard sqlite3_open(accountsPath, &accounts) == SQLITE_OK else { throw ToolError("fixture accounts") }

        let accountsSQL = """
        CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER VARCHAR, ZACCOUNTDESCRIPTION VARCHAR, ZUSERNAME VARCHAR);
        INSERT INTO ZACCOUNT (ZIDENTIFIER, ZACCOUNTDESCRIPTION, ZUSERNAME) VALUES
          ('\(accountA.lowercased())', 'Work', 'work@example.com'),
          ('unrelated-id', 'Other', 'other@example.com');
        """

        guard sqlite3_exec(accounts, accountsSQL, nil, nil, nil) == SQLITE_OK else { throw ToolError("fixture accounts sql") }

        sqlite3_close(accounts)

        database = MailDatabase(indexPath: path, root: root.path, accountsPath: accountsPath)

        try write(MailFixture.emlx(MailFixture.multipart), account: accountA, mailbox: "INBOX.mbox", relative: "Data/1/Messages/1000.emlx")
        try write(MailFixture.emlx(MailFixture.htmlOnly), account: accountA, mailbox: "INBOX.mbox", relative: "Data/1/Messages/1001.partial.emlx")
        try write(MailFixture.emlx("Subject: x\r\nContent-Type: text/plain\r\n\r\nhidden\u{200B}\u{202E}text found by walking"), account: accountA, mailbox: "INBOX.mbox", relative: "Data/9/9/Messages/1007.emlx")
    }

    private func write(_ data: Data, account: String, mailbox: String, relative: String) throws {
        let file = root.appendingPathComponent(account).appendingPathComponent(mailbox).appendingPathComponent("STORE-1").appendingPathComponent(relative)

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}
