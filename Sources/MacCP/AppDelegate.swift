import AppKit
import ServiceManagement
import MacCPCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let paths = Paths.standard
    private var statusItem: NSStatusItem?
    private var store: ConfigStore?
    private var clients: ClientStore?
    private var handler: MCPHandler?
    private var server: MCPHTTPServer?
    private var boundPort: UInt16 = 0
    private var startupError: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let store = try ConfigStore.load(from: paths.configFile)
            self.store = store
            let clients = try ClientStore.load(from: paths.clientsFile, legacyTokenFile: paths.tokenFile, migrateTools: store.current.enabledTools)
            self.clients = clients

            let tools = Registry.makeTools(runner: OSAScriptRunner(), confirmer: AlertConfirmer(), config: store)
            let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: paths.auditFile))
            self.handler = handler

            let server = MCPHTTPServer(handler: handler, clients: clients, port: UInt16(clamping: store.current.port))
            self.server = server

            Task {
                do {
                    boundPort = try await server.start()
                } catch {
                    startupError = "Could not listen on 127.0.0.1:\(store.current.port): \(error.localizedDescription)"
                }

                refreshTitle()
            }
        } catch {
            startupError = "Startup failed: \(error.localizedDescription)"
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "envelope.badge.shield.half.filled", accessibilityDescription: "MacCP")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        refreshTitle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
    }

    private func refreshTitle() {
        statusItem?.button?.toolTip = startupError ?? (boundPort == 0 ? "MacCP starting" : "MacCP listening on 127.0.0.1:\(boundPort)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status: String

        if let startupError {
            status = startupError
        } else if boundPort == 0 {
            status = "Starting"
        } else {
            status = "Listening on 127.0.0.1:\(boundPort)"
        }

        let header = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let toolsMenu = NSMenu()

        for spec in handler?.allSpecs ?? [] {
            let suffix = spec.tier == .send ? "  (sends, asks you each time)" : ""
            let item = NSMenuItem(title: spec.name + suffix, action: #selector(toggleTool(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = spec.name
            item.state = (store?.isEnabled(spec.name) ?? false) ? .on : .off
            toolsMenu.addItem(item)
        }

        let tools = NSMenuItem(title: "Tools (master switch for all clients)", action: nil, keyEquivalent: "")
        tools.submenu = toolsMenu
        menu.addItem(tools)

        let clientsItem = NSMenuItem(title: "Clients", action: nil, keyEquivalent: "")
        clientsItem.submenu = clientsMenu()
        menu.addItem(clientsItem)
        menu.addItem(.separator())

        var permissionsTitle = "Check permissions…"

        if let store {
            let problems = PermissionChecker.problemCount(PermissionChecker(config: store).check())

            if problems > 0 {
                permissionsTitle += "  (\(problems) need attention)"
            }
        }

        menu.addItem(action(permissionsTitle, #selector(checkPermissions)))
        menu.addItem(.separator())
        menu.addItem(action("Copy MCP URL", #selector(copyURL)))

        let login = action("Launch at login", #selector(toggleLaunchAtLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(action("Open audit log", #selector(openAudit)))
        menu.addItem(action("Open config folder", #selector(openConfig)))
        menu.addItem(.separator())
        menu.addItem(action("Quit MacCP", #selector(quit)))
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self

        return item
    }

    private var url: String { "http://127.0.0.1:\(boundPort)/mcp" }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp

        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            fail(error)

            return
        }

        if service.status == .requiresApproval {
            notify("macOS needs your approval", detail: "Open System Settings, then General, then Login Items, and allow MacCP.")
        }
    }

    @objc private func toggleTool(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let store else { return }

        do {
            try store.setEnabled(name, sender.state != .on)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func copyURL() { copy(url) }

    private func clientsMenu() -> NSMenu {
        let menu = NSMenu()
        let specs = handler?.allSpecs ?? []

        for client in clients?.all ?? [] {
            let item = NSMenuItem(title: "\(client.name)  (\(client.tools.count) tools)", action: nil, keyEquivalent: "")
            let submenu = NSMenu()

            for spec in specs {
                var title = spec.name

                if spec.tier == .send {
                    title += "  (sends, asks you each time)"
                }

                if !(store?.isEnabled(spec.name) ?? false) {
                    title += "  (off in master switch)"
                }

                let toggle = NSMenuItem(title: title, action: #selector(toggleClientTool(_:)), keyEquivalent: "")
                toggle.target = self
                toggle.representedObject = ["client": client.name, "tool": spec.name] as NSDictionary
                toggle.state = client.tools.contains(spec.name) ? .on : .off
                submenu.addItem(toggle)
            }

            submenu.addItem(.separator())
            submenu.addItem(clientAction("Copy token", #selector(copyClientToken(_:)), client.name))
            submenu.addItem(clientAction("Copy Claude Code setup command", #selector(copyClientClaudeCommand(_:)), client.name))
            submenu.addItem(clientAction("Copy pi / localcode setup commands", #selector(copyClientPiCommand(_:)), client.name))
            submenu.addItem(.separator())
            submenu.addItem(clientAction("Rotate token…", #selector(rotateClient(_:)), client.name))
            submenu.addItem(clientAction("Remove client…", #selector(removeClient(_:)), client.name))
            item.submenu = submenu
            menu.addItem(item)
        }

        if !(clients?.all.isEmpty ?? true) {
            menu.addItem(.separator())
        }

        menu.addItem(action("Add client…", #selector(addClient)))

        return menu
    }

    private func clientAction(_ title: String, _ selector: Selector, _ name: String) -> NSMenuItem {
        let item = action(title, selector)
        item.representedObject = name

        return item
    }

    private func clientName(_ sender: NSMenuItem) -> String? {
        sender.representedObject as? String
    }

    private func fail(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        NSAlert(error: error).runModal()
    }

    private func notify(_ message: String, detail: String) {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }

    @objc private func toggleClientTool(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String], let name = info["client"], let tool = info["tool"] else { return }

        do {
            try clients?.setTool(client: name, tool: tool, enabled: sender.state != .on)
        } catch {
            fail(error)
        }
    }

    @objc private func copyClientToken(_ sender: NSMenuItem) {
        guard let name = clientName(sender), let client = clients?.client(named: name) else { return }

        copy(client.token)
    }

    @objc private func copyClientClaudeCommand(_ sender: NSMenuItem) {
        guard let name = clientName(sender), let client = clients?.client(named: name) else { return }

        copy("claude mcp add --transport http maccp-\(client.name.lowercased().replacingOccurrences(of: " ", with: "-")) \(url) --header \"Authorization: Bearer \(client.token)\"")
    }

    @objc private func copyClientPiCommand(_ sender: NSMenuItem) {
        guard let name = clientName(sender), let client = clients?.client(named: name) else { return }

        copy("""
        export MACCP_TOKEN=\(client.token)
        PI_CODING_AGENT_DIR=~/.localcode pi mcp add maccp --url \(url) --bearer-token-env-var MACCP_TOKEN
        """)
    }

    private func confirm(_ message: String, detail: String, button: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: button)

        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc private func rotateClient(_ sender: NSMenuItem) {
        guard let name = clientName(sender) else { return }

        guard confirm("Rotate the token for \(name)?", detail: "The old token stops working at once. The new token is copied to the clipboard.", button: "Rotate") else { return }

        do {
            if let client = try clients?.rotate(name: name) {
                copy(client.token)
            }
        } catch {
            fail(error)
        }
    }

    @objc private func removeClient(_ sender: NSMenuItem) {
        guard let name = clientName(sender) else { return }

        guard confirm("Remove the client \(name)?", detail: "Its token stops working at once.", button: "Remove") else { return }

        do {
            try clients?.remove(name: name)
        } catch {
            fail(error)
        }
    }

    @objc private func addClient() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Add a client"
        alert.informativeText = "Give the program a short name, such as localcode or hermes. It starts with read-only tools. Its token is copied to the clipboard."

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Client name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            if let client = try clients?.add(name: field.stringValue.trimmingCharacters(in: .whitespaces)) {
                copy(client.token)
            }
        } catch {
            fail(error)
        }
    }

    @objc private func openAudit() {
        if FileManager.default.fileExists(atPath: paths.auditFile.path) {
            NSWorkspace.shared.open(paths.auditFile)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([paths.logsDirectory])
        }
    }

    @objc private func openConfig() {
        NSWorkspace.shared.open(paths.supportDirectory)
    }

    @objc private func checkPermissions() {
        guard let store else { return }

        let checker = PermissionChecker(config: store)
        presentPermissions(checker, items: checker.check())
    }

    private enum PermissionAction {
        case request
        case settings(SettingsPane)
        case close
    }

    private func presentPermissions(_ checker: PermissionChecker, items: [PermissionItem]) {
        NSApp.activate(ignoringOtherApps: true)

        let problems = PermissionChecker.problemCount(items)
        let alert = NSAlert()
        alert.alertStyle = problems == 0 ? .informational : .warning
        alert.messageText = problems == 0 ? "Every permission MacCP needs is in place" : "\(problems) permission\(problems == 1 ? "" : "s") need attention"
        alert.informativeText = "Only permissions needed by the tools you have enabled count as problems."

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 260))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let textView = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.isEditable = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = PermissionChecker.render(items)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        alert.accessoryView = scroll

        var actions: [PermissionAction] = []

        if items.contains(where: { $0.canPrompt }) {
            alert.addButton(withTitle: "Request Access")
            actions.append(.request)
        }

        if let pane = checker.firstSettingsPane(items) {
            alert.addButton(withTitle: pane == .fullDiskAccess ? "Open Full Disk Access" : "Open Settings")
            actions.append(.settings(pane))
        }

        alert.addButton(withTitle: "Close")
        actions.append(.close)

        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue

        guard index >= 0, index < actions.count else { return }

        switch actions[index] {
        case .request:
            Task {
                let updated = await checker.requestMissing()
                presentPermissions(checker, items: updated)
            }
        case .settings(let pane):
            if pane == .fullDiskAccess {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }

            NSWorkspace.shared.open(pane.url)
        case .close:
            break
        }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}
