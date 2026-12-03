import Foundation

public enum Registry {
    public static func makeTools(
        runner: ScriptRunning,
        confirmer: Confirming,
        config: ConfigStore,
        mail: MailDatabase = MailDatabase(),
        messages: MessagesDatabase = MessagesDatabase()
    ) -> [Tool] {
        let calendar = CalendarAccess()

        return [
            MailListMailboxesTool(database: mail),
            MailListMessagesTool(database: mail),
            MailReadMessageTool(database: mail),
            MailSearchTool(database: mail),
            MailSendTool(runner: runner, confirmer: confirmer, config: config),
            MessagesListChatsTool(database: messages),
            MessagesRecentTool(database: messages),
            CalendarListCalendarsTool(access: calendar),
            CalendarListEventsTool(access: calendar)
        ]
    }
}
