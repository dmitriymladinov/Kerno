# Kerno

Kerno is a free, open-source menu bar toolkit for Mac (macOS 14 or later, Apple silicon and Intel). System stats, sound, a translator that works offline, disk tools, and clipboard history live in one small panel, with no account and zero telemetry.

## Download

Grab the latest ready-to-use disk image from [Releases](https://github.com/dmitriymladinov/Kerno/releases/latest):

- **Apple silicon (M1, M2, M3, M4, M5):** [Download Kerno-1.1.0-Apple-Silicon.dmg](https://github.com/dmitriymladinov/Kerno/releases/download/v1.1.0/Kerno-1.1.0-Apple-Silicon.dmg)
- **Intel Mac:** [Download Kerno-1.1.0-Intel.dmg](https://github.com/dmitriymladinov/Kerno/releases/download/v1.1.0/Kerno-1.1.0-Intel.dmg)

Open the DMG, drag **Kerno** to **Applications**, and launch it. Launch at Login can be toggled anytime from the panel.

> [!NOTE]
> **First launch (macOS Gatekeeper):** Kerno is free and currently not notarized with a paid Apple Developer ID. If macOS blocks the first launch:
> 1. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to Kerno.
> 2. If macOS says the app is "damaged and can't be opened", remove the download quarantine attribute in Terminal and open it again:
>    ```bash
>    xattr -cr /Applications/Kerno.app
>    ```
> You can also build Kerno yourself from source below.

## Screenshots

Click the Kerno icon in the menu bar to open the main window, then switch between its five tabs at the top. The buttons at the bottom are the same on every tab. From left to right: keep the Mac awake, keep it awake with the lid closed, launch at login, and quit.

### System

See how busy your Mac is right now: processor, graphics, memory, and temperature. The apps that use the most are listed too, so you can quickly find what is slowing things down.

![System: CPU, GPU, memory, and temperature](docs/screenshots/01-system.jpg)

### Sound

Set the speaker and microphone volume, or mute them with one click. Each app that plays sound gets its own slider, so you can turn music down without touching a call.

![Sound: output, microphone, and app volumes](docs/screenshots/02-sound.jpg)

### Translator

Type or paste text and get the translation below. The language is detected automatically, and after a one-time download it all works without internet.

![Offline translator](docs/screenshots/03-translator.jpg)

### Disk

Check how much space is left, how fast the drive is working, and whether it is healthy. **Disk Cleanup** helps you remove caches, logs, and Trash.

![Disk: space, activity, drive details, and cleanup](docs/screenshots/04-disk.jpg)

### Settings

Turn the quick panel on or off, hold <kbd>⌘</kbd> and drag its buttons to reorder them, and click a keyboard shortcut to change it.

![Settings: quick panel and keyboard shortcuts](docs/screenshots/05-settings.jpg)

### Clipboard history

Find the text, links, images, and files you copied earlier. Press <kbd>⌘</kbd><kbd>B</kbd> and click an item to paste it. The preview on the right lets you pin, translate, share, or delete it.

![Clipboard history](docs/screenshots/06-clipboard.jpg)

### Quick panel

Press <kbd>⌃</kbd><kbd>⌘</kbd><kbd>B</kbd> to open the main tools on top of any app. From left to right: keyboard and screen cleaning, disk cleanup, app uninstaller, clipboard history, and translator.

![Quick panel](docs/screenshots/07-quick-panel.jpg)

## Using Kerno

- **System:** see CPU, GPU, memory, swap, and temperature, with the apps that use the most.
- **Sound:** set output and microphone volume, plus a separate volume for each app, up to 200%.
- **Translator:** translate between 49 languages on Apple silicon (and from Punjabi and Zulu) or 11 on Intel, offline after a one-time download. Select text in any app and press <kbd>⌃</kbd><kbd>⌘</kbd><kbd>T</kbd> to see the translation next to it.
- **Disk:** check free space, live read and write speed, and drive health, or clean up caches, logs, and Trash.
- **Clipboard history:** press <kbd>⌘</kbd><kbd>B</kbd>, then click an item to paste it. Hold <kbd>⌘</kbd> to select several items or <kbd>⇧</kbd> to select a range. You can also search, pin, translate, and share items.
- **Quick panel:** press <kbd>⌃</kbd><kbd>⌘</kbd><kbd>B</kbd> to reach the main tools from anywhere. Change the button order and both shortcuts in Settings, or turn the panel off.
- **App uninstaller:** move an app to the Trash together with its related files.
- **Keyboard and screen cleaning:** lock the keys and black out the screen while you wipe them. Press <kbd>Esc</kbd> five times or click the button to leave.
- **Keep awake:** stop the Mac from sleeping, including with the lid closed.
- The app follows macOS language preferences. It includes English, Russian, Simplified Chinese, Japanese, Korean, Hindi, German, French, Spanish, and Brazilian Portuguese.

## Permissions

macOS asks for these when a feature needs them:

- **Accessibility:** pasting from the clipboard history, translating selected text, and locking the keyboard.
- **System audio recording:** changing the volume of individual apps.
- **Administrator password:** asked once, for keeping the Mac awake with the lid closed. It adds a rule at `/etc/sudoers.d/kerno-pmset` limited to that single sleep setting. If you uninstall Kerno, remove it with `sudo rm -f /etc/sudoers.d/kerno-pmset`.

## Data and compatibility

Clipboard and translation history stay on your Mac, encrypted with AES-256. Unpinned clipboard items are removed after 14 days. Items that password managers mark as hidden are not saved. Text is translated on your Mac, and the internet is needed only to download the translator (about 2.2 GB on Apple silicon).

Separate app volumes need macOS 14.2 or later. Intel Macs use different, smaller translation models than Apple silicon. Glass is used on macOS 26 or later, and earlier versions show a blurred background.

## Build from source

Build Kerno from source on a Mac with Xcode, Swift 6 or later, and Python 3:

```bash
git clone https://github.com/dmitriymladinov/Kerno.git
cd Kerno
./build.sh --dmg
```

The build creates `dist/Kerno.app` for both Mac types and a separate disk image for Apple silicon and Intel. Add `--install` to copy Kerno to Applications and open it.

The first disk image build installs two Python packages in a local virtual environment for the installer layout.

## Development

Run the tests, then verify the disk images from the build step:

```bash
swift test
./Tests/verify-dmg.sh
```

## Support Kerno

Kerno is free. Sponsorship is optional and unlocks no extra features. When the **Sponsor** button is available, you can use it to support development through GitHub Sponsors.

Bug reports and translation fixes are welcome. Please remove personal information from screenshots and logs before sharing them in [Issues](https://github.com/dmitriymladinov/Kerno/issues).

## License

[MIT](LICENSE) © 2026 dmitriymladinov
