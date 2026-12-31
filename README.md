<img src="docs/icon.png" width="128" alt="Dapplegrim's icon, a white dappled horse with an orange mane">

# Dapplegrim

Android file transfer for Mac. Called Droidferry up to version 0.1.3.

![Choosing how to connect an Android phone, dragging four photos in from Finder while a small horse gallops along the progress line, opening one, mirroring the phone's screen and copying a screenshot of it](docs/demo.gif)

- Drop files on the Dock icon to send them to the phone's Downloads folder
- Drag recent screenshots, recordings and downloads out to your Mac
- Browse the phone's storage and SD cards, with drag and drop both ways
- See photos and videos as a grid of thumbnails, or everything as a list
- Sort by name, date, size or kind, and group by kind, date or size
- Press Space to preview a file without saving it, and use the arrow keys to go through the folder
- Move files to another folder on the phone: drag them onto a folder, or choose Move… and open the folder they should go to
- Copy files with ⌘C to paste them in Finder, and paste files or a picture from your Mac with ⌘V
- Select several files to save, preview or delete them together
- Stop a transfer partway, and keep or remove what was already copied
- Copy a screenshot of the phone's screen to the clipboard with ⇧⌘C, ready to paste (needs USB debugging)
- Drop an APK on the Dock icon to install it (needs USB debugging)
- Mirror the phone's screen in a window and work it with the mouse and keyboard, with its Back, Home and Recent Apps buttons and the screenshot beside it (needs USB debugging)
- See the apps you installed on the phone: open, stop or uninstall one, erase its data, or save its APK to your Mac (needs USB debugging)
- Copy one app's newest logs, or only its last crash, to the clipboard, ready to paste into a bug report or an AI chat (needs USB debugging)

Files are copied under a temporary name and renamed once complete, so a cancelled
transfer does not leave a broken file behind.

![A phone folder shown as a grid of photo thumbnails, grouped by date](docs/grid.png)

## Install

Paste this in Terminal. It downloads the newest version, puts it in Applications and opens it:

    curl -fsSL https://raw.githubusercontent.com/suryodayach/dapplegrim/main/install.sh | bash

Or install it by hand:

1. [Download Dapplegrim.zip](https://github.com/suryodayach/dapplegrim/releases/latest/download/Dapplegrim.zip).
   This link always gives the newest version, for Apple Silicon and Intel Macs.
2. Open the zip and move Dapplegrim to Applications.
3. Open Dapplegrim.

Installed by hand, macOS blocks Dapplegrim the first time. Apple has not checked the
app, because that needs a paid developer account.

<img src="docs/not-opened.png" width="260" alt="The macOS message that says Dapplegrim was not opened, with the buttons Move to Trash and Done">

1. Click **Done**, not Move to Trash.
2. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
3. Confirm with your password or Touch ID.

The Terminal command does not get this message, because macOS only checks apps that a
browser downloaded. Either way Apple has not checked the app, so the source is here to
read, and you can build it yourself as shown below.

## Requirements

macOS 14 or later, an Android phone and a USB cable. There are two ways to connect,
and the app walks you through both:

| | Just move files | Everything |
|---|---|---|
| **On the phone** | Choose **File transfer** when you plug it in | Turn on USB debugging once |
| **Browse, send, save, rename, move, delete** | Yes | Yes |
| **Screenshots, mirroring, installing APKs and the Apps page** | No | Yes |
| **Previews of videos** | No | Yes |

You can start with the first and add the second later, with **File → Set Up USB
Debugging**. When both are on, Dapplegrim uses USB debugging.

Just moving files needs nothing else. It has only been tried on the
phones listed under [Phones people have tried](#phones-people-have-tried), so please add yours.
Files over 32 MB sent this way get the date they were sent. A phone that can't move
files this way says so. To show the right dates when the phone and the Mac are set to different time
zones, Dapplegrim makes an empty hidden folder on the phone for an instant as it connects, and removes it.

For USB debugging, Dapplegrim uses the `adb` you already have, or downloads Google's
official one after you agree. `adb` is not included in this repository or the app.
A computer you approve for USB debugging can read files and install apps on the
phone. Only approve your own, and turn USB debugging off when you are finished.
Dapplegrim reminds you when you quit.

Mirroring uses the server of [scrcpy](https://github.com/Genymobile/scrcpy), an open-source project
under the Apache License 2.0. It is not included either: the first time you mirror, Dapplegrim asks,
downloads version 5.2 from scrcpy's own release on GitHub, and keeps it only if it is exactly the file
they published. adb runs it on the phone while the mirror window is open. Nothing is installed there.

Closing the window asks whether to quit or keep Dapplegrim running. It stays in the Dock and the menu bar.

![The setup guide, with a choice between just moving files and everything](docs/setup.png)

## Phones people have tried

| Phone | Android | Just move files | Everything |
|---|---|---|---|
| Motorola Edge 60 Pro | 17 | ✅ | ✅ |

Tried it on yours? [Tell us in a short form](https://github.com/suryodayach/dapplegrim/issues/new?template=phone-report.yml)
and it goes on this list, whether it worked or not. It takes a minute and needs a GitHub account.

## Updates

About once a day, Dapplegrim asks GitHub for the newest version number and tells you if yours is
older. It doesn't install anything by itself. To update, install it again as shown above.

## Uninstall

Quit Dapplegrim, then drag it from Applications to the Trash. In Finder,
**Go → Applications** opens that folder.

To also remove its settings and the copy of adb it may have downloaded, paste this
in Terminal:

    rm -rf /Applications/Dapplegrim.app ~/Applications/Dapplegrim.app ~/Library/Application\ Support/Dapplegrim
    defaults delete org.dapplegrim.Dapplegrim

If you used it when it was called Droidferry, its old settings are removed with:

    defaults delete org.droidferry.Droidferry

Nothing is installed on the phone. Turn USB debugging off there if you no longer need it.

## Build from source

You only need this to work on Dapplegrim or to build it yourself. To use the app,
follow Install above.

    scripts/build-app.sh                       # dist/Dapplegrim.app
    UNIVERSAL=1 ZIP=1 scripts/build-app.sh     # Apple Silicon and Intel, zipped to share

## Test

    scripts/test.sh                            # no phone needed
    scripts/test.sh emulator-5554              # also runs on a device
    DAPPLEGRIM_TEST_MTP=<serial> scripts/test.sh   # a phone with File transfer and USB debugging both on

The app itself leaves emulators out. To see them while working on Dapplegrim:

    defaults write org.dapplegrim.Dapplegrim showEmulators -bool YES

Device tests write only to new `dapplegrim-test-*` and `dapplegrim-mtp-test-*` items and remove them. The
private storage test uses the cache folder of the first debuggable app it finds.

## Code layout

- `Sources/DapplegrimCore`: talking to the phone, through adb (`ADB`) or its File transfer mode (`MTP`), plus sorting and grouping. No interface code.
- `Sources/Dapplegrim/Model`: devices, the open folder, the transfer queue, thumbnails and previews.
- `Sources/Dapplegrim/Views`: the window and menu bar panel. `Views/Files` has the list and grid.

## License

MIT
