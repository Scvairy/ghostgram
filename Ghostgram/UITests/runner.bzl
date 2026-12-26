"""A test runner for an app whose bundle isn't called as its target."""

load("@build_bazel_rules_apple//apple:providers.bzl", "AppleDeviceTestRunnerInfo", "AppleTestRunnerInfo", "apple_provider")

def _bundle_name_test_runner_impl(ctx):
    base = ctx.attr.runner[AppleTestRunnerInfo]
    template = ctx.actions.declare_file(ctx.label.name + ".template.sh")

    # rules_apple's script looks for Payload/<name of the .ipa>.app: Telegram.ipa holds Ghostgram.app. The test rule
    # fills %(test_host_bundle_name)s in with the app's `bundle_name`.
    ctx.actions.expand_template(
        template = base.test_runner_template,
        output = template,
        substitutions = {"/Payload/${TEST_HOST_NAME}.app": "/Payload/%(test_host_bundle_name)s.app"},
    )
    return [
        apple_provider.make_apple_test_runner_info(
            execution_requirements = base.execution_requirements,
            execution_environment = base.execution_environment,
            test_environment = base.test_environment,
            test_runner_template = template,
        ),
        ctx.attr.runner[AppleDeviceTestRunnerInfo],
        DefaultInfo(runfiles = ctx.attr.runner[DefaultInfo].default_runfiles),
    ]

bundle_name_test_runner = rule(
    implementation = _bundle_name_test_runner_impl,
    attrs = {
        "runner": attr.label(
            mandatory = True,
            providers = [AppleTestRunnerInfo, AppleDeviceTestRunnerInfo],
        ),
    },
)
