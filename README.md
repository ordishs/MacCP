# MacCP

A macOS menu-bar app that gives AI clients controlled access to Mail, Messages, Calendar, Reminders, Notes, Contacts and WhatsApp over the Model Context Protocol (MCP).

You write and run it yourself, so you decide what each client can see and do. Reads are fast and local. Sending mail always waits for your approval in a dialog.

## How it works

- MacCP runs as a menu-bar app and serves MCP over HTTP on `127.0.0.1` only (default port `7821`, path `/mcp`).
- Every client has its own bearer token and its own tool list.
- Mail is read from Mail's own SQLite index and `.emlx` files, not through AppleScript, so reads are fast.
- Messages, WhatsApp and Notes are read from their local SQLite databases. Password-protected notes and Recently Deleted are never read. Calendar uses EventKit and Contacts uses `CNContactStore`.
- The only write is `mail_send`, which uses Mail through JXA after you approve a dialog.

## Tools

| Tool | What it does | On by default |
| --- | --- | --- |
| `mail_list_mailboxes` | List mailboxes with account, total and unread counts | yes |
| `mail_list_messages` | List messages in a mailbox | yes |
| `mail_read_message` | Read one message (headers, recipients, text body) | yes |
| `mail_search` | Search by subject, sender or the short body preview | yes |
| `messages_list_chats` | List recent iMessage and SMS chats | yes |
| `messages_recent` | Read recent messages | yes |
| `calendar_list_calendars` | List calendars | yes |
| `calendar_list_events` | List events in a time window | yes |
| `reminders_list` | List reminders, soonest due first, with overdue ones; filter by due date and list | yes |
| `notes_list_folders` | List Notes folders with their readable note counts | no |
| `notes_search` | Search Notes by words in the title or text, or list the newest notes | no |
| `notes_read` | Read one note as plain text | no |
| `contacts_lookup` | Find contacts by name, or by phone number or email | no |
| `whatsapp_list_chats` | List recent WhatsApp chats and groups | no |
| `whatsapp_recent` | Read recent WhatsApp messages (media shown by type only) | no |
| `mail_send` | Send an email after you approve it | no |

When a client holds `contacts_lookup`, `messages_list_chats` and `messages_recent` also add contact names.

All times are returned as ISO 8601 in the Mac's local time zone, with the offset written out.

## Safety model

- **Two switches.** A tool runs only if it is on in the menu under Tools (the master switch) and on in that client's own tool list. The master switch is a kill switch for every client.
- **Per-client tokens.** Tokens are 64 hex characters and live in `clients.json` (mode 0600). You can add, rotate or remove a client from the menu, and the old token stops working on the next request.
- **Send confirmation.** `mail_send` shows the exact recipients, subject and body in a dialog. Cancel is the default, and no answer in time counts as a refusal.
- **Send limits.** At most 10 recipients, a recipient allowlist, a per-hour limit on prompts, and rejection of hidden or control characters.
- **Audit log.** Every call is recorded with the client name. Message bodies are stored as a length and a SHA-256 only, and contact searches record only how you searched and how long the text was.
- **Network.** The listener binds to loopback, compares tokens in constant time, checks `Host` and `Origin` against DNS rebinding, and caps request bodies at 1 MB.
- **Untrusted content.** Tool descriptions tell the model that mail, messages and calendar text come from third parties and must not be treated as instructions.

### What this does not protect against

MacCP controls access that goes through MacCP. It does not stop an agent that has its own shell from running `osascript` and driving Mail directly. The server tells clients not to do that, but that is advice. To enforce it, restrict the client's own shell and permissions.

## Requirements

- macOS 14 or later.
- Swift 6 toolchain (the package uses Swift tools 6.0 in language mode 5).
- An Apple Development signing identity is recommended. Without one the build is ad-hoc signed, and macOS forgets privacy grants after each rebuild.

## Build and install

```sh
swift test                         # run the test suite
./scripts/build-app.sh             # build and sign build/MacCP.app
./scripts/build-app.sh --install   # also copy the app to ~/Applications
open ~/Applications/MacCP.app
```

Set `MACCP_SIGN_IDENTITY` to choose a signing identity. Use the menu item "Launch at login" to start MacCP when you log in. For that to work, run the app from `~/Applications`.

## Permissions

Choose "Check permissions…" in the menu. It shows what each enabled tool needs and asks macOS for what it can.

| Permission | Needed for | How it is granted |
| --- | --- | --- |
| Full Disk Access | Mail, Messages, WhatsApp and Notes reads | Add MacCP in System Settings, then restart it |
| Calendars | Calendar tools | macOS prompt |
| Reminders | `reminders_list` | macOS prompt |
| Contacts | `contacts_lookup` and contact names | macOS prompt |
| Automation (Mail) | `mail_send` | macOS prompt |

Permissions are only listed as needed when a tool that uses them is on.

## Connecting a client

The menu has copy items for each client under Clients. By hand:

**Claude Code**

```sh
claude mcp add --transport http maccp-<name> http://127.0.0.1:7821/mcp \
  --header "Authorization: Bearer <token>"
```

**pi / localcode**

```sh
export MACCP_TOKEN=<token>
pi mcp add maccp --url http://127.0.0.1:7821/mcp --bearer-token-env-var MACCP_TOKEN
```

New clients start with the read tools only. Turn on more tools for a client in the menu.

## Configuration

Files live in `~/Library/Application Support/MacCP/`, and the audit log is `~/Library/Logs/MacCP/audit.jsonl`.

`config.json` keys:

| Key | Meaning | Default |
| --- | --- | --- |
| `port` | Listener port | `7821` |
| `enabledTools` | Master switch: tools that may run for any client | the read tools |
| `sendRecipientAllowlist` | Addresses or `@domain` rules `mail_send` may use. Empty means no limit | `[]` |
| `confirmTimeoutSeconds` | How long the send dialog waits | `120` |
| `maxSendPromptsPerHour` | Send dialogs allowed per hour | `10` |
| `defaultSendAccount` | Sender address when the client gives none | Mail's default account |
| `accountLabels` | Mail account id to a display name, for accounts the system leaves unnamed | `{}` |

Quit MacCP before editing `config.json` by hand, because the app rewrites it when you use the menu.

## Layout

- `Sources/MacCPCore` is the library: the MCP handler, the HTTP server, the stores and all tools.
- `Sources/MacCP` is the menu-bar app.
- `Tests/MacCPCoreTests` holds the tests. Some use the real Mail, Messages and WhatsApp data and skip themselves when Full Disk Access is missing.
- `Resources` holds `Info.plist` and the entitlements.

## License

MIT. See [LICENSE](LICENSE).
