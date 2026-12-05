# Appearance, text size, and the minimum-OS device

Read this only when the change needs checking in light mode, at a different text size, or on iOS 26. The baseline launch in [../SKILL.md](../SKILL.md) covers everything else.

## Appearance and text size

Pool simulators are shared, so change the app before the simulator. Use these in order:

1. **The app's own appearance setting.** Go to Settings, run `"$AD" scroll down` until `id=AppAppearancePicker` exists, press it, then press `label=Light`, `label=Dark`, or `label=System`. `get attrs id=AppAppearancePicker` reads the choice from `"value"`. After the baseline's `--uitest-reset-app-appearance`, Baros is Dark, so Light is the variant to check. The choice survives relaunch. Restore it with a baseline relaunch, which resets it, and confirm the value reads `Dark` again.
2. **Per-launch overrides**, which last only for that launch:
   - `--uitest-accessibility-dynamic-type` forces accessibility size 3 on the app shell.
   - `--uitest-reduce-motion` makes the rest timer behave as if Reduce Motion were on.
   - `--uitest-inspect-app-appearance` adds a `UITestAppAppearance` element whose value reads `<choice>, <icon>, <effective scheme>`.
3. **Simulator-wide settings,** only when the change is about following the system, such as the `System` appearance or a text size other than accessibility 3. These persist for every later session on the device, so:
   - Read the current values first. `"$AD" settings text-size` prints something like `Text size is large`. agent-device can't read appearance, so use the read-only `xcrun simctl ui <udid> appearance`. The doctor prints both values.
   - Change them with `"$AD" settings text-size accessibility-large` or `"$AD" settings appearance dark`. Then relaunch with `open --relaunch`, because a running app adopts a new text size only at its next configuration change.
   - Before Cleanup, set each value back with `"$AD" settings text-size <original>` and `"$AD" settings appearance <original>`. Read them again, and write the original and restored values in `README.txt`.

The pool's normal values are text size `large` and appearance `light`. If the doctor shows something else, another session left it. Mention it, but don't change it. Never run `settings reset-keychain`, which wipes every app's keychain on the device, and never change another app's permissions.

## The iOS 26 device

Baros's deployment target is iOS 26, and the pool's iPhone 17 Pro (iOS 26 minimum), `51E510C9-BCF0-4DF4-B137-C6C492802064`, covers it. This isn't part of every check. Do it only when the change has code that behaves differently on iOS 26, such as an `if #available` branch or an API that's new in iOS 27, or when the user asks.

The same build runs on both runtimes, so there's no second build:

1. Release your iOS 27 slot first, following Cleanup, because a session gets one device at a time. Then run `doctor.sh 51E510C9-BCF0-4DF4-B137-C6C492802064` and `device_open` it.
2. Install the same `$APP`, and run the doctor with the app.
3. Run only the steps that reach the version-specific code.
4. Report the device separately, such as "iPhone 17 Pro (iOS 26 minimum), iOS 26.4". Then release the device.
