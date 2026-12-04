import Foundation

public enum Registry {
    public static func makeTools(
        runner: ScriptRunning,
        confirmer: Confirming,
        config: ConfigStore,
        mail suppliedMail: MailDatabase? = nil,
        messages: MessagesDatabase = MessagesDatabase(),
        whatsapp: WhatsAppDatabase = WhatsAppDatabase(),
        contacts suppliedContacts: ContactsProviding? = nil,
        reminders suppliedReminders: ReminderSource? = nil,
        notes: NotesDatabase = NotesDatabase()
    ) -> [Tool] {
        let mail = suppliedMail ?? MailDatabase(accountLabels: { config.current.accountLabels })
        let calendar = CalendarAccess()
        let directory = ContactDirectory(provider: suppliedContacts ?? LiveContacts())

        return [
            MailListMailboxesTool(database: mail),
            MailListMessagesTool(database: mail),
            MailReadMessageTool(database: mail),
            MailSearchTool(database: mail),
            MailSendTool(runner: runner, confirmer: confirmer, config: config),
            MessagesListChatsTool(database: messages, contacts: directory, config: config),
            MessagesRecentTool(database: messages, contacts: directory, config: config),
            ContactsLookupTool(directory: directory),
            WhatsAppListChatsTool(database: whatsapp),
            WhatsAppRecentTool(database: whatsapp),
            CalendarListCalendarsTool(access: calendar),
            CalendarListEventsTool(access: calendar),
            RemindersListTool(source: suppliedReminders ?? EventKitReminders()),
            NotesListFoldersTool(database: notes),
            NotesSearchTool(database: notes),
            NotesReadTool(database: notes)
        ]
    }
}
