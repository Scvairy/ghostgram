// Session restore (GGSessionRestore, compiled into TelegramUI): the app reopens what was on screen when it is
// launched again soon after it stopped (an update installed over it, a crash, the system ending it). Declared
// here so the menu (Interface) and TelegramUI both reach the settings; Interface touches them on register.

import Foundation
import GGCore

public enum GGSessionSettings {
    /// Reopen the tab, folder (with the read chats it kept showing), chats, topics and profiles of the last session.
    public static let restore = GGSetting<Bool>("interface.session.restore", default: true)
    /// How long after the app last ran the session is still restored, in minutes (a string for the choice row).
    public static let lifetime = GGSetting<String>("interface.session.lifetime", default: "10")

    /// Keep the voice or round video message being recorded on disk while it is recorded, so one that was never
    /// sent because the app hung (and was force quit) or crashed comes back at the next launch (GGRecordingRecovery).
    public static let recoverRecordings = GGSetting<Bool>("interface.session.recoverRecordings", default: true)

    /// Pull a chat down by its title to minimize it to a tab, with the screens under it (GGChatTabs).
    public static let chatTabs = GGSetting<Bool>("interface.chatTabs", default: true)

    public static let lifetimeOptions: [String] = ["1", "5", "10", "30", "60", "1440"]

    public static var lifetimeSeconds: Double {
        return (Double(GGSessionSettings.lifetime.value) ?? 10.0) * 60.0
    }
}
