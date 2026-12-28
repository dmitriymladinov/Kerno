# Kerno

Kerno is a free menu bar toolkit for Mac (macOS 14 or later, Apple silicon and Intel). System stats, sound, a translator that works offline, disk tools and clipboard history live in one small panel. No account and no telemetry.

<p align="center">
  <img src="docs/screenshots/01-system.jpg" width="32%" alt="System tab: CPU, GPU, memory and temperature">
  <img src="docs/screenshots/02-sound.jpg" width="32%" alt="Sound tab: output, microphone and app volumes">
  <img src="docs/screenshots/03-translator.jpg" width="32%" alt="Offline translator tab">
</p>
<p align="center">
  <img src="docs/screenshots/04-disk.jpg" width="32%" alt="Disk tab: space, speed, drive health and cleanup">
  <img src="docs/screenshots/05-settings.jpg" width="32%" alt="Settings tab: quick panel and keyboard shortcuts">
</p>

## Features

- **System:** CPU, GPU, memory, swap and temperature, with the apps that use the most.
- **Sound:** output and microphone volume, plus a separate volume for each app, up to 200%.
- **Translator:** 11 languages, offline after a one-time download. Select text in any app and press <kbd>⌃</kbd><kbd>⌘</kbd><kbd>T</kbd> to see the translation next to it.
- **Disk:** free space, live read and write speed, drive health, and cleanup of caches, logs and Trash.
- **Clipboard history:** search, preview, pin, translate, share, and paste several items at once.
- **App uninstaller:** moves an app to the Trash together with its related files.
- **Keyboard and screen cleaning:** locks the keys and blacks out the screen while you wipe them. Press <kbd>Esc</kbd> five times or click the button to leave.
- **Keep awake:** stops the Mac from sleeping, including with the lid closed.

## Clipboard history

Press <kbd>⌘</kbd><kbd>B</kbd> to open it, then click an item to paste it. Hold <kbd>⌘</kbd> to select several items or <kbd>⇧</kbd> to select a range.

![Clipboard history](docs/screenshots/06-clipboard.jpg)

## Quick panel

Press <kbd>⌃</kbd><kbd>⌘</kbd><kbd>B</kbd> to reach the main tools from anywhere. You can change the button order and both shortcuts in Settings, or turn the panel off.

![Quick panel](docs/screenshots/07-quick-panel.jpg)

## Install

Download `Kerno.dmg` from [Releases](https://github.com/dmitriymladinov/Kerno/releases/latest), open it and drag **Kerno** to **Applications**.

> [!NOTE]
> **First launch:** Kerno is not notarized with a paid Apple Developer ID, so macOS may block it:
> 1. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Kerno.
> 2. If macOS says the app is "damaged and can't be opened", run `xattr -cr /Applications/Kerno.app` in Terminal and open it again.

## Permissions

macOS asks for these when a feature needs them:

- **Accessibility:** pasting from the clipboard history, translating selected text and locking the keyboard.
- **System audio recording:** changing the volume of individual apps.
- **Administrator password:** asked once, for keeping the Mac awake with the lid closed. It adds a rule at `/etc/sudoers.d/kerno-pmset` limited to that single sleep setting (remove it with `sudo rm -f /etc/sudoers.d/kerno-pmset` if you uninstall Kerno).

## Privacy

- Clipboard and translation history stay on your Mac, encrypted with AES-256. Unpinned clipboard items are removed after 14 days.
- Items that password managers mark as hidden are not saved.
- Text is translated on your Mac. The internet is needed only to download the translator, about 2.2 GB on Apple silicon.

## Compatibility

- Separate app volumes need macOS 14.2 or later.
- Intel Macs use different, smaller translation models than Apple silicon.
- The interface follows the system language: English, Russian, German, Spanish, French, Hindi, Japanese, Korean, Brazilian Portuguese and Simplified Chinese.

## Build from source

You need a Mac with Xcode and Swift 6 or later. In the project folder, run:

```bash
./build.sh --dmg
```

The app and the disk image appear in `dist`. Add `--install` to copy Kerno to Applications and open it. To run the tests, use `swift test`.
