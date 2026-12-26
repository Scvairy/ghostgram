// The app's side of Ghostgram/UITests: a signed-in account without a server, and a walk over the
// menu's screens. Debug builds only, and only with the `--ui-test` launch arguments.

import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import GGCore
import GGSettingsUI

/// GHOST hook target: AppDelegate, where Ghostgram's own files live. A UI test gets an empty folder of its
/// own, as Telegram's data does (docs/ui-testing.md): the walk must not depend on earlier settings.
func ggLaunchDataPath(appGroupPath: String) -> String {
    #if DEBUG
    if CommandLine.arguments.contains("--ui-test") {
        let path = appGroupPath + "/telegram-ui-tests-ghostgram"
        let _ = try? FileManager.default.removeItem(atPath: path)
        let _ = try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: nil)
        return path
    }
    #endif
    return appGroupPath
}

/// GHOST hook target: AppDelegate, before the shared context reads the accounts. Returns `signal` itself
/// outside a UI test that asked for an account.
func ggAfterUITestAccount<T>(_ signal: Signal<T, NoError>, rootPath: String, accountManager: AccountManager<TelegramAccountManagerTypes>, networkArguments: NetworkInitializationArguments, encryptionParameters: ValueBoxEncryptionParameters) -> Signal<T, NoError> {
    #if DEBUG
    if GGUITestSupport.isSignedIn {
        return GGUITestSupport.prepareAccount(rootPath: rootPath, accountManager: accountManager, networkArguments: networkArguments, encryptionParameters: encryptionParameters)
        |> mapToSignal { _ -> Signal<T, NoError> in
            return signal
        }
    }
    #endif
    return signal
}

#if DEBUG
enum GGUITestSupport {
    /// `--ui-test-signed-in` works only next to `--ui-test`: that one moves the app to a data folder it
    /// wipes at every launch, so the made-up account never meets a real one.
    static let isSignedIn: Bool = CommandLine.arguments.contains("--ui-test") && CommandLine.arguments.contains("--ui-test-signed-in")

    /// `accountWithId` opens an empty database as an unauthorized account; the app then opens the same
    /// database itself. The first account lives until the process ends: its files assert that they are
    /// released on their own queues.
    private static var seedAccount: UnauthorizedAccount?

    /// Writes an authorized state for a made-up user, the way the composer harness does
    /// (Tests/ComposerHarness/AppContext/HarnessAccount.swift). The proxy points at a closed loopback port,
    /// so no MTProto connection leaves the machine and no server can answer that the login is invalid.
    static func prepareAccount(rootPath: String, accountManager: AccountManager<TelegramAccountManagerTypes>, networkArguments: NetworkInitializationArguments, encryptionParameters: ValueBoxEncryptionParameters) -> Signal<Void, NoError> {
        return accountManager.transaction { transaction -> AccountRecordId in
            let _ = updateProxySettingsInteractively(transaction: transaction) { _ in
                let loopback = ProxyServerSettings(host: "127.0.0.1", port: 1, connection: .socks5(username: nil, password: nil))
                return ProxySettings(enabled: true, servers: [loopback], activeServer: loopback, useForCalls: false)
            }
            let id = transaction.createRecord([.environment(AccountEnvironmentAttribute(environment: .test))])
            transaction.setCurrentId(id)
            return id
        }
        |> mapToSignal { id -> Signal<AccountResult, NoError> in
            return accountWithId(
                accountManager: accountManager,
                networkArguments: networkArguments,
                id: id,
                encryptionParameters: encryptionParameters,
                supplementary: true,
                isSupportUser: false,
                rootPath: rootPath,
                beginWithTestingEnvironment: true,
                backupData: nil,
                auxiliaryMethods: AccountAuxiliaryMethods(fetchResource: { _, _, _, _ in
                    return nil
                }, fetchResourceMediaReferenceHash: { _ in
                    return .single(nil)
                }, prepareSecretThumbnailData: { _ in
                    return nil
                }, backgroundUpload: { _, _, _ in
                    return .single(nil)
                }),
                shouldKeepAutoConnection: false
            )
        }
        |> mapToSignal { result -> Signal<Void, NoError> in
            guard case let .unauthorized(account) = result else {
                preconditionFailure("A UI test's database must start empty")
            }
            self.seedAccount = account
            return account.postbox.transaction { transaction -> Void in
                // Not 777000: the app treats Telegram's service account specially.
                let peerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(10000001))
                // The Settings tab opens only once its user is known.
                let user = TelegramUser(id: peerId, accessHash: nil, firstName: "UI", lastName: "Test", username: nil, phone: "10000000000", photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: .preset(.blue), backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
                transaction.updatePeersInternal([user], update: { _, updated in updated })
                transaction.setState(AuthorizedAccountState(
                    isTestingEnvironment: true,
                    masterDatacenterId: 2,
                    peerId: peerId,
                    state: nil,
                    invalidatedChannels: []
                ))
            }
        }
        |> take(1)
    }

    private static var walk: GGUITestScreenWalk?

    static func start(context: AccountContext, navigationController: NavigationController) {
        guard self.isSignedIn, CommandLine.arguments.contains("--ui-test-walk"), self.walk == nil else {
            return
        }
        self.walk = GGUITestScreenWalk(context: context, navigationController: navigationController)
    }
}

/// Opens the next screen at every tap on its button, which sits in a window of its own above the app.
/// The button's accessibility value is the state the test reads: `<number>/<count> <state> <screen id>`.
private final class GGUITestScreenWalk: NSObject {
    private struct Screen {
        let id: String
        let open: (@escaping (ViewController) -> Void) -> Void
    }

    private let navigationController: NavigationController
    private let screens: [Screen]
    private let window: UIWindow
    private let button = UIButton(type: .system)
    private var index = -1

    init(context: AccountContext, navigationController: NavigationController) {
        self.navigationController = navigationController

        var screens: [Screen] = [
            Screen(id: "root", open: { push in push(ggMakeSettingsController(context: context)) })
        ]
        // The menu's own search index: every category and tab a user can reach, the features' own included.
        for item in ggSettingsSearchItems(context: context) where item.id.hasPrefix("ghostgram.category.") || item.id.hasPrefix("ghostgram.tab.") {
            screens.append(Screen(id: item.id, open: { push in item.open(context, push) }))
        }
        // Telegram's screen with Ghostgram's rows in it: a wrong row order there crashed it (13.5.2).
        screens.append(Screen(id: "telegram.debug", open: { push in
            if let controller = context.sharedContext.makeDebugSettingsController(context: context) {
                push(controller)
            }
        }))
        self.screens = screens

        // Away from the status bar and with a background of its own: a transparent button at the top got no
        // touches (docs/ios27-windows-and-touches.md).
        let screenHeight = navigationController.view.bounds.height
        let frame = CGRect(x: 0.0, y: screenHeight - 84.0, width: 60.0, height: 44.0)
        if let scene = navigationController.view.window?.windowScene {
            self.window = UIWindow(windowScene: scene)
            self.window.frame = frame
        } else {
            self.window = UIWindow(frame: frame)
        }

        super.init()

        self.button.frame = CGRect(origin: CGPoint(), size: frame.size)
        self.button.backgroundColor = .white
        self.button.setTitle("Next", for: .normal)
        self.button.accessibilityIdentifier = "gg.ui-test.next"
        self.button.addTarget(self, action: #selector(self.next), for: .touchUpInside)
        let host = UIViewController()
        host.view.addSubview(self.button)
        self.window.rootViewController = host
        self.window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1.0)
        self.window.isHidden = false
        self.report("ready", id: "-")
    }

    private func report(_ state: String, id: String) {
        self.button.accessibilityValue = "\(self.index + 1)/\(self.screens.count) \(state) \(id)"
    }

    @objc private func next() {
        guard self.index + 1 < self.screens.count else {
            return
        }
        self.index += 1
        let index = self.index
        let screen = self.screens[index]
        self.report("opening", id: screen.id)
        self.navigationController.popToRoot(animated: false)
        screen.open({ [weak self] controller in
            guard let self, self.index == index else {
                return
            }
            self.navigationController.pushViewController(controller, animated: false)
            self.waitUntilShown(controller, id: screen.id, index: index)
        })
    }

    /// Shown, and still there half a second later: rows and previews are laid out by then.
    private func waitUntilShown(_ controller: ViewController, id: String, index: Int) {
        guard self.index == index else {
            return
        }
        let isShown = controller.isViewLoaded && controller.view.window != nil && self.navigationController.topViewController === controller
        DispatchQueue.main.asyncAfter(deadline: .now() + (isShown ? 0.5 : 0.1), execute: { [weak self] in
            if isShown {
                self?.report("shown", id: id)
            } else {
                self?.waitUntilShown(controller, id: id, index: index)
            }
        })
    }
}
#endif
