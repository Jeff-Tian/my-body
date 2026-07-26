# fastlane snapshot OS mismatch fix

**Problem:** iOS 26.4 simulator actually runs runtime 26.4.1, but `xcrun simctl list devices` groups it under `-- iOS 26.4 --`. `FastlaneCore::DeviceManager.simulators` parses that header, so every `Device.os_version` is `"26.4"`. snapshot builds `-destination '...,OS=#{device.os_version}'`, which xcodebuild rejects because the real runtime is 26.4.1. Setting `ios_version` in Snapfile only affects *matching*, not the emitted `OS=` value.

**Fix:** `fastlane/device_os_version_patch.rb` monkey-patches `FastlaneCore::DeviceManager.simulators` to rewrite each simulator's `os_version` with the real value from `xcrun xctrace list devices` (which does report 26.4.1). `fastlane/Fastfile` loads it via `require_relative 'device_os_version_patch'` before any snapshot action.

**Do not** remove the patch when `simctl` and `xctrace` agree — leaving it in place is a no-op and protects against future runtime/header drift.
