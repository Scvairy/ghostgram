import Foundation
import AccountContext
import TelegramCore
import TelegramUIPreferences
import TelegramPresentationData
import SwiftSignalKit

// Only portable, device-local switches. Never transfer tokens, account identifiers,
// notification exceptions, sound file paths or passcode settings.
enum GGTelegramSwitch: String, CaseIterable {
    case includeChannels, countMessages, sounds, vibration, previews, lockScreenNames, allAccounts
    case suggestAnimatedEmoji, dynamicPackOrder, raiseToListen, pauseMusic, nextMediaOnTap, saveEditedPhotos

    func title(_ strings: PresentationStrings) -> String {
        switch self {
        case .includeChannels: return strings.Notifications_Badge_IncludeChannels
        case .countMessages: return strings.Notifications_Badge_CountUnreadMessages
        case .sounds: return strings.Notifications_InAppNotificationsSounds
        case .vibration: return strings.Notifications_InAppNotificationsVibrate
        case .previews: return strings.Notifications_InAppNotificationsPreview
        case .lockScreenNames: return strings.Notifications_DisplayNamesOnLockScreen
        case .allAccounts: return strings.NotificationSettings_ShowNotificationsAllAccounts
        case .suggestAnimatedEmoji: return strings.StickerPacksSettings_SuggestAnimatedEmoji
        case .dynamicPackOrder: return strings.StickerPacksSettings_DynamicOrder
        case .raiseToListen: return strings.Settings_RaiseToListen
        case .pauseMusic: return strings.Settings_PauseMusicOnRecording
        case .nextMediaOnTap: return strings.Appearance_ShowNextMediaOnTap
        case .saveEditedPhotos: return strings.Settings_SaveEditedPhotos
        }
    }

    struct Change {
        let key: GGTelegramSwitch
        let value: Bool
    }

    static func snapshot(_ context: AccountContext) -> Signal<[String: Bool], NoError> {
        return context.sharedContext.accountManager.transaction { transaction -> [String: Bool] in
            let n = transaction.getSharedData(ApplicationSpecificSharedDataKeys.inAppNotificationSettings)?.get(InAppNotificationSettings.self) ?? .defaultSettings
            let s = transaction.getSharedData(ApplicationSpecificSharedDataKeys.stickerSettings)?.get(StickerSettings.self) ?? .defaultSettings
            let m = transaction.getSharedData(ApplicationSpecificSharedDataKeys.mediaInputSettings)?.get(MediaInputSettings.self) ?? .defaultSettings
            let d = transaction.getSharedData(ApplicationSpecificSharedDataKeys.mediaDisplaySettings)?.get(MediaDisplaySettings.self) ?? .defaultSettings
            let g = transaction.getSharedData(ApplicationSpecificSharedDataKeys.generatedMediaStoreSettings)?.get(GeneratedMediaStoreSettings.self) ?? .defaultSettings
            let values: [GGTelegramSwitch: Bool] = [
                .includeChannels: n.totalUnreadCountIncludeTags.contains(.channel),
                .countMessages: n.totalUnreadCountDisplayCategory == .messages,
                .sounds: n.playSounds, .vibration: n.vibrate, .previews: n.displayPreviews,
                .lockScreenNames: n.displayNameOnLockscreen, .allAccounts: n.displayNotificationsFromAllAccounts,
                .suggestAnimatedEmoji: s.suggestAnimatedEmoji, .dynamicPackOrder: s.dynamicPackOrder,
                .raiseToListen: m.enableRaiseToSpeak, .pauseMusic: m.pauseMusicOnRecording,
                .nextMediaOnTap: d.showNextMediaOnTap, .saveEditedPhotos: g.storeEditedPhotos
            ]
            return Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
        }
    }

    static func apply(_ changes: [Change], context: AccountContext) -> Signal<Void, NoError> {
        guard !changes.isEmpty else { return .single(()) }
        return context.sharedContext.accountManager.transaction { transaction -> Void in
            for change in changes {
                let value = change.value
                switch change.key {
                case .suggestAnimatedEmoji, .dynamicPackOrder:
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.stickerSettings) { entry in
                        var settings = entry?.get(StickerSettings.self) ?? .defaultSettings
                        if change.key == .suggestAnimatedEmoji { settings.suggestAnimatedEmoji = value }
                        else { settings.dynamicPackOrder = value }
                        return SharedPreferencesEntry(settings)
                    }
                case .raiseToListen, .pauseMusic:
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.mediaInputSettings) { entry in
                        let settings = entry?.get(MediaInputSettings.self) ?? .defaultSettings
                        return SharedPreferencesEntry(change.key == .raiseToListen ? settings.withUpdatedEnableRaiseToSpeak(value) : settings.withUpdatedPauseMusicOnRecording(value))
                    }
                case .nextMediaOnTap:
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.mediaDisplaySettings) { entry in
                        let settings = entry?.get(MediaDisplaySettings.self) ?? .defaultSettings
                        return SharedPreferencesEntry(settings.withUpdatedShowNextMediaOnTap(value))
                    }
                case .saveEditedPhotos:
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.generatedMediaStoreSettings) { entry in
                        let settings = entry?.get(GeneratedMediaStoreSettings.self) ?? .defaultSettings
                        return SharedPreferencesEntry(settings.withUpdatedStoreEditedPhotos(value))
                    }
                default:
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.inAppNotificationSettings) { entry in
                        var settings = entry?.get(InAppNotificationSettings.self) ?? .defaultSettings
                        switch change.key {
                        case .includeChannels:
                            if value { settings.totalUnreadCountIncludeTags.insert(.channel) }
                            else { settings.totalUnreadCountIncludeTags.remove(.channel) }
                        case .countMessages: settings.totalUnreadCountDisplayCategory = value ? .messages : .chats
                        case .sounds: settings.playSounds = value
                        case .vibration: settings.vibrate = value
                        case .previews: settings.displayPreviews = value
                        case .lockScreenNames: settings.displayNameOnLockscreen = value
                        case .allAccounts: settings.displayNotificationsFromAllAccounts = value
                        default: return entry
                        }
                        return SharedPreferencesEntry(settings)
                    }
                }
            }
        }
    }
}
