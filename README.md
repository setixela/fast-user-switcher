# Fast User Switcher

A standalone macOS menu bar app for moving through the local profiles visible in Apple's Fast User Switching menu. It selects a profile and leaves authentication to macOS. Use Touch ID when offered or type your password into the system prompt. Switching keeps existing sessions running.

| Action | Default global shortcut |
| --- | --- |
| Next account | Control + Option + Command + → |
| Previous account | Control + Option + Command + ← |

The order runs left to right across each row, then down, wrapping at both ends. With two profiles either direction selects the other one. You can also choose **Next Account** or **Previous Account** from the app's two-person menu bar icon.

## Build, install and run

Use a Mac with Xcode or Command Line Tools providing Swift and a macOS 14 or newer SDK. The build targets macOS 14+ on the host architecture. The menu integration follows the macOS 27 prototype and depends on the system UI. Earlier releases may lack the required menu structure.

From the repository root run

```sh
make test
make
open "build/Fast User Switcher.app"
```

The Makefile compiles directly with the selected Apple toolchain, checks the plist and verifies an ad hoc signature. It downloads no dependencies. Use the same architecture, SDK and compiler for repeat builds. The app is locally signed and has no notarization.

For persistent installation, copy the bundle from `build` to Applications in Finder before first launch and open that copy. Avoid overwriting an existing copy or running two switchers with the same shortcuts. There is no Dock icon. Launch the utility in **each account** where you want shortcuts, optionally adding it under System Settings → General → Login Items & Extensions. Preferences and permissions are per user.

## Setup and privacy

1. In System Settings → Menu Bar, show Apple's **Fast User Switching** control. Keep it visible and make sure at least two profiles are available.
2. Grant the app **Accessibility** under Privacy & Security. This lets it open the system menu and press a profile button.
3. If Accessibility omits a usable name, the app requests **Screen & System Audio Recording** permission for local text recognition. macOS grants broad screen access. The app uses ScreenCaptureKit to capture only the matching Control Center window in memory and runs Apple Vision on unresolved profile tiles. It records no audio. You can decline and use the system menu manually.
4. Relaunch after granting access if needed. Moving or rebuilding an ad hoc signed copy may require granting access again.

The utility reads local login and full names from Open Directory. It saves only shortcut preferences. It keeps no screenshots, profile history or switch logs, makes no network requests, and never reads, stores or types credentials.

## Change shortcuts

Open **Settings…** from the app icon. Choose a key and modifiers for each direction and click **Apply**. **Reset to Defaults** immediately tries to restore the pair above. The key choices use physical US positions for arrows, letters and digits. Include at least one of Control, Option or Command. Shift is optional.

Duplicate combinations and failed macOS registrations are rejected. A registration conflict leaves the previous pair and saved preferences intact if rollback succeeds. If macOS fails to unregister a key during rollback or replacement, the app disables all shortcut handling and keeps saved preferences unchanged. Quit and relaunch to free any reserved keys and restore the saved pair. If registration fails at startup, neither shortcut is active. Use the menu or choose a free pair. macOS may intercept reserved combinations or shortcuts belonging to a foreground app even when registration succeeds.

## Limits and checks

- The app uses MenuBarAgent's Accessibility menu bars (including `AXExtrasMenuBar`) and requires a single Control Center window identified by the user menu identifier or the English title “Fast User Switching”. Buttons must pass a visibility hit test and expose a local account name or an explicit user profile or account role description. Missing metadata or localized labels can prevent switching even with recording permission. Updates, hidden controls, scrolling, unusual layouts or a changed menu can prevent detection. Only detected visible tiles participate. The app never scrolls or creates accounts.
- Each tile must resolve to one distinct local account, including the current console user exactly once. Matching ignores case and whitespace differences. Duplicate names, truncation, unsupported scripts, guest or network profiles and inaccessible windows can prevent switching. Conflicting OCR account candidates or any change in account order between two reads cancel selection. OCR can still misread text, and macOS can change the menu between verification and selection. Check the selected account before authenticating.
- `make test` exercises wraparound, panel evidence, OCR conflicts, reordered, ambiguous and missing identities, unregister failures, shortcut validation, simulated registration conflicts, rollback, swaps, reset and isolated preferences. It does not switch users.
- For a live check, use a test Mac with multiple accounts. Verify both directions, wraparound and session continuity, then remap, quit, reopen and reset. Check denied permissions and a shortcut held by another app. Use only the macOS authentication UI.

## Uninstall

Choose **Quit Fast User Switcher**, remove any login item and privacy grants, and move the app to Trash. To discard saved shortcuts, run `defaults delete local.fastuserswitcher.menu` in each account that used it. The repository's `build` folder contains disposable local outputs.
