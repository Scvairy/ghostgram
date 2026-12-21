import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ItemListUI
import PresentationDataUtils
import PromptUI
import GGCore
import GGSettingsUI

/// «Зеркала»: the mirror domains of one site (owner 2026-12-21: «a list you can populate with domains for
/// previews»): an «add» row, the domains (a tap offers to remove one), «restore defaults», a footer.
private final class GGTikTokMirrorsArguments {
    let add: () -> Void
    let select: (String) -> Void
    let reset: () -> Void

    init(add: @escaping () -> Void, select: @escaping (String) -> Void, reset: @escaping () -> Void) {
        self.add = add
        self.select = select
        self.reset = reset
    }
}

private enum GGTikTokMirrorsEntry: ItemListNodeEntry {
    case add(String)
    case domain(Int, String)
    case empty(String)
    case footer(String)
    case reset(String)

    var section: ItemListSectionId {
        switch self {
        case .add:
            return 0
        case .domain, .empty, .footer:
            return 1
        case .reset:
            return 2
        }
    }

    var stableId: Int {
        switch self {
        case .add:
            return 0
        case .empty:
            return 1
        case let .domain(index, _):
            return 100 + index
        case .footer:
            return 100_000
        case .reset:
            return 100_001
        }
    }

    static func <(lhs: GGTikTokMirrorsEntry, rhs: GGTikTokMirrorsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    static func ==(lhs: GGTikTokMirrorsEntry, rhs: GGTikTokMirrorsEntry) -> Bool {
        switch (lhs, rhs) {
        case let (.add(a), .add(b)), let (.empty(a), .empty(b)), let (.footer(a), .footer(b)), let (.reset(a), .reset(b)):
            return a == b
        case let (.domain(i, a), .domain(j, b)):
            return i == j && a == b
        default:
            return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! GGTikTokMirrorsArguments
        switch self {
        case let .add(text):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: text, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.add()
            })
        case let .domain(_, domain):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: domain, label: "", sectionId: self.section, style: .blocks, disclosureStyle: .none, action: {
                arguments.select(domain)
            })
        case let .empty(text), let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .reset(text):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: text, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.reset()
            })
        }
    }
}

func ggMakeTikTokMirrorsScreen(menuContext: GGMenuContext, source: GGPostSource) -> ViewController {
    let context = menuContext.context
    let setting = GGTikTokSettings.mirrorDomains(for: source)
    let defaults: [String]
    let siteName: String
    switch source {
    case .tikTok:
        defaults = GGTikTokLinks.defaultTikTokMirrors
        siteName = "TikTok"
    case .instagram:
        defaults = GGTikTokLinks.defaultInstagramMirrors
        siteName = "Instagram"
    }

    let arguments = GGTikTokMirrorsArguments(add: {
        menuContext.present(promptController(context: context, text: GGStrings.TikTok.Mirrors.prompt, value: nil, placeholder: defaults.first, characterLimit: 253, apply: { value in
            guard let value, let domain = GGTikTokLinks.normalizedMirrorDomain(value, source: source) else {
                return
            }
            var domains = setting.value
            if !domains.contains(domain) {
                domains.append(domain)
                setting.set(domains)
            }
        }))
    }, select: { domain in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let actionSheet = ActionSheetController(presentationData: presentationData)
        actionSheet.setItemGroups([
            ActionSheetItemGroup(items: [
                ActionSheetTextItem(title: domain, parseMarkdown: false),
                ActionSheetButtonItem(title: GGStrings.TikTok.Mirrors.remove, color: .destructive, action: { [weak actionSheet] in
                    actionSheet?.dismissAnimated()
                    setting.set(setting.value.filter { $0 != domain })
                })
            ]),
            ActionSheetItemGroup(items: [
                ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, color: .accent, font: .bold, action: { [weak actionSheet] in
                    actionSheet?.dismissAnimated()
                })
            ])
        ])
        menuContext.present(actionSheet)
    }, reset: {
        setting.set(defaults)
    })

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, setting.signal, GGLocalization.shared.languageCodeSignal)
    |> map { presentationData, domains, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var entries: [GGTikTokMirrorsEntry] = [.add(GGStrings.TikTok.Mirrors.add)]
        if domains.isEmpty {
            entries.append(.empty(GGStrings.TikTok.Mirrors.empty))
        } else {
            for (index, domain) in domains.enumerated() {
                entries.append(.domain(index, domain))
            }
        }
        entries.append(.footer(GGStrings.TikTok.Mirrors.footer(site: siteName)))
        if domains != defaults {
            entries.append(.reset(GGStrings.TikTok.Mirrors.reset))
        }
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(GGStrings.TikTok.Mirrors.title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back), animateChanges: false)
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }
    return ItemListController(context: context, state: signal)
}
