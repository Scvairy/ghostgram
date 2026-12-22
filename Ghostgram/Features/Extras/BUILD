load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

# Feature module GGExtras (W5-SG): the Swiftgram user features Ghostgram did not have yet, written as
# Ghostgram features. Settings and the policy read by upstream call sites live in GGFeaturesShared
# (Sources/Extras). May depend on everything below TelegramUI; never on TelegramUI or another
# GG<Feature> module (FOUNDATION_SPEC §1.1).
swift_library(
    name = "GGExtras",
    module_name = "GGExtras",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":GGExtrasHooks",
        "//Ghostgram/GGCore:GGCore",
        "//Ghostgram/GGHooks:GGHooks",
        "//Ghostgram/GGSettingsUI:GGSettingsUI",
        "//Ghostgram/Features/Shared:GGFeaturesShared",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/Display:Display",
        "//submodules/ContextUI:ContextUI",
        "//submodules/AppBundle:AppBundle",
        "//submodules/UndoUI:UndoUI",
        # «Папки» in a profile's menu: the chat list's folder rules and the folders it may show.
        "//submodules/ChatListUI:ChatListUI",
        "//submodules/PeerInfoUI:PeerInfoUI",
        "//submodules/ChatInterfaceState:ChatInterfaceState",
        # «Переслать без автора»: the picker's comment and «Запланировать» (as in Telegram's forward).
        "//submodules/TextFormat:TextFormat",
        "//submodules/TelegramUI/Components/ChatScheduleTimeController:ChatScheduleTimeController",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# UI points with AccountContext (selection panel buttons, link menu, in-app browser). Below every
# module that calls them: ChatMessageSelectionInputPanelNode, TelegramUI.
swift_library(
    name = "GGExtrasHooks",
    module_name = "GGExtrasHooks",
    srcs = glob([
        "Hooks/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//Ghostgram/GGCore:GGCore",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/AccountContext:AccountContext",
        "//submodules/Display:Display",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Points TelegramCore itself calls (in-chat search fallback, restriction text): compiled INTO
# TelegramCore, like //Ghostgram/GGHooks:TelegramCoreHookSources.
filegroup(
    name = "TelegramCoreSources",
    srcs = glob(["Core/**/*.swift"]),
    visibility = ["//visibility:public"],
)

# The folder submenu's rules (Sources/Profile/GGFolderMembership.swift). Run with `Make.py test`
#   --target //Ghostgram/Features/Extras:GGExtrasTests
swift_library(
    name = "GGExtrasTestsLib",
    module_name = "GGExtrasTestsLib",
    testonly = True,
    srcs = glob(["Tests/**/*.swift"]),
    deps = [
        ":GGExtras",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
    ],
)

ios_test_runner(
    name = "GGExtrasTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "GGExtrasTests",
    minimum_os_version = "15.0",
    runner = ":GGExtrasTestRunner",
    deps = [":GGExtrasTestsLib"],
    visibility = ["//visibility:public"],
)
