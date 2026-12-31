load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "MinimizedContainer",
    module_name = "MinimizedContainer",
    srcs = glob([
        "Sources/**/*.swift",
    ]) + [
        # GHOST: the grid of tabs (GGTabGridContainer)
        "//Ghostgram/GGHooks:MinimizedContainerHookSources",
    ],
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
	"//submodules/SSignalKit/SwiftSignalKit",
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
        "//submodules/TelegramPresentationData",
        "//submodules/AccountContext",
        "//submodules/UIKitRuntimeUtils",
        "//submodules/ComponentFlow",
        "//submodules/Components/MultilineTextComponent",
        "//submodules/Components/BundleIconComponent",
        "//submodules/TelegramUI/Components/PlainButtonComponent",
        "//submodules/TelegramUI/Components/AlertComponent",
        "//submodules/TelegramUI/Components/GlassControls",
        "//Ghostgram/GGCore:GGCore",
    ],
    visibility = [
        "//visibility:public",
    ],
)
