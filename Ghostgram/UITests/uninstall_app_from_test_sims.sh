#!/bin/bash
# pre_action of GhostgramScreensUITests' runner. The runner reuses one "BAZEL_TEST_<device>_<os>" simulator, and
# installd keeps an installed app whose build number is unchanged, so without this a run can test the previous
# build (Tests/WidgetHarness/Tools does the same). Touches only the simulators the tests made.
set -u
for udid in $(xcrun simctl list devices | grep -E "BAZEL_TEST_.*\(Booted\)" | grep -oE "[0-9A-F-]{36}"); do
  xcrun simctl listapps "$udid" 2>/dev/null | plutil -convert json -o - - 2>/dev/null \
    | python3 -c '
import json, sys
for bundle_id, app in json.load(sys.stdin).items():
    if app.get("Path", "").endswith("/Ghostgram.app") or "GhostgramScreensUITests" in bundle_id:
        print(bundle_id)' 2>/dev/null \
    | while read -r bundle_id; do xcrun simctl uninstall "$udid" "$bundle_id" >/dev/null 2>&1 || true; done
done
exit 0
