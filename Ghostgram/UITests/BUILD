# Opens every Ghostgram screen in the real app, about five minutes, no login. Run after every move to a new
# Telegram-iOS version:
#   python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache test \
#    --configurationPath <configuration.json> --codesigningInformationPath <directory> \
#    --target //Ghostgram/UITests:GhostgramScreensUITests

load("@build_bazel_rules_apple//apple:ios.bzl", "ios_ui_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")
load(":runner.bzl", "bundle_name_test_runner")

# Opens every screen of the Ghostgram menu in the real app (README.md here).

sh_binary(
    name = "UninstallAppFromTestSims",
    srcs = ["uninstall_app_from_test_sims.sh"],
)

ios_test_runner(
    name = "Simulator",
    device_type = "iPhone 18 Pro",
    os_version = "27.2",
    pre_action = ":UninstallAppFromTestSims",
)

bundle_name_test_runner(
    name = "Runner",
    runner = ":Simulator",
)

swift_library(
    name = "GhostgramScreensUITestsLib",
    testonly = True,
    srcs = glob(["Sources/**/*.swift"]),
    module_name = "GhostgramScreensUITestsLib",
    tags = ["manual"],
)

ios_ui_test(
    name = "GhostgramScreensUITests",
    size = "large",
    env = {"REUSE_GLOBAL_SIMULATOR": "1"},
    minimum_os_version = "15.0",
    runner = ":Runner",
    # Manual, as Telegram's own iOSAppUITestSuite: it builds the whole app.
    tags = [
        "exclusive",
        "manual",
    ],
    test_host = "//Telegram",
    deps = [":GhostgramScreensUITestsLib"],
)
