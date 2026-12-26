
load("@rules_cc//cc:objc_library.bzl", "objc_library")

objc_library(
    name = "ImageDCT",
    enable_modules = True,
    module_name = "ImageDCT",
    srcs = glob([
        "Sources/**/*.m",
        "Sources/**/*.mm",
        "Sources/**/*.c",
        "Sources/**/*.cpp",
        "Sources/**/*.h",
    ]),
    hdrs = glob([
        "PublicHeaders/**/*.h",
    ]),
    includes = [
        "PublicHeaders",
    ],
    copts = [
        # GHOST: optimized in debug builds too. Every frame of every custom emoji is decoded here, and the NEON
        # intrinsics are about 24x as slow at -O0: a full reaction grid can't keep up and plays in slow motion.
        "-O2",
    ],
    sdk_frameworks = [
        "Foundation",
        "Accelerate",
    ],
    visibility = [
        "//visibility:public",
    ],
)
