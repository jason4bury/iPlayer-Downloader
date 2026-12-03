<p align="center">
  <img src="assets/iPlayer-Downloader.png" alt="iPlayer Downloader icon" width="128">
</p>

# iPlayer Downloader

Find and download BBC iPlayer and BBC Sounds programmes with get_iplayer.

![Version](https://img.shields.io/badge/version-v1.00-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/iPlayer-Downloader)

## ✨ Features

iPlayer Downloader is a PowerShell/WPF tool for finding and downloading BBC TV and radio programmes, so you can watch or listen later without the internet, on any player or TV. It's a friendly window on [get_iplayer](https://github.com/get-iplayer/get_iplayer), the free, open-source BBC iPlayer and Sounds downloader, which does the actual downloading.

- **TV and Radio lists**: every programme you can download now, with pictures, newest first. **Find** as you type (with **Clear**), pick a channel, sort by newest, A to Z or **leaving soon**, and hide the ones you've already got.
- **Programme details**: a big picture, the episode, channel, length, when it was shown, when it leaves iPlayer, and the description.
- **All episodes**: every episode of a series the BBC has now, older ones included.
- **Get from a link...**: paste a BBC iPlayer or BBC Sounds web address to download one episode or a whole series.
- **Downloads**: one after another (or up to three at once) with a progress bar, speed and time left. **Stop**, **Try again**, **What happened** (what get_iplayer said), **Play** and **Show in folder**. Waiting downloads carry on the next time the app opens.
- **Following**: follow a programme to see all its episodes in one place. **Get new ones** downloads the episodes you haven't got, and it can do that by itself each time the app opens.
- **Downloaded**: everything downloaded with get_iplayer on this PC (by this app or from the command line), with **Play**, **Show in folder** and **Download again**.
- **Settings**: where TV and radio programmes go, a folder for each programme, TV quality (the best there is, up to 1080p, down to small files), radio quality (up to 320k), subtitles (a `.srt` file, or inside the video too) and downloads at once.
- **get_iplayer looked after**: if it isn't installed, **Install get_iplayer** fetches the newest Windows installer from get_iplayer's own GitHub page, checks it against get_iplayer's SHA-256 file, and starts it. Once a day the app checks for a newer get_iplayer and offers to update it.
- GOT IT, IN QUEUE and LEAVING SOON marks, keys (**Enter**, **Delete**, **Ctrl+F**), remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.

## 🖼️ Screenshots

![iPlayer Downloader main window](docs/screenshots/main-window.png)

*The programmes in the screenshot are made up.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- [get_iplayer](https://github.com/get-iplayer/get_iplayer_win32/releases/latest) for Windows. The app can install it for you.
- To be in the UK. You need a TV Licence to download BBC TV programmes, just as you do to watch them on iPlayer; radio programmes don't need one.

## 📦 Installation

1. Download `iPlayer-Downloader-v1.00.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **iPlayer Downloader.cmd** in the unzipped folder. It makes an **iPlayer Downloader** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.
3. If get_iplayer isn't installed, press **Install get_iplayer** at the top of the window.

Nothing is installed by iPlayer Downloader itself and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start iPlayer Downloader.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\iPlayer Downloader v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\iPlayer Downloader.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start iPlayer Downloader (the shortcut, the Start menu, or **iPlayer Downloader.cmd**).
2. **TV** and **Radio** list what you can download now. The first time each day the lists take about half a minute to come from the BBC.
3. Type in **Find a programme**, or pick a channel. Pick a programme to see more about it.
4. Press **Download** (or double-click it, or press Enter). It shows in **Downloads** on the right, with how far it's got.
5. **All episodes** gets every episode of the series. **Follow** keeps the programme in **Following**, where **Get new ones** downloads the episodes you haven't got.
6. When a download is done, **Play** opens it. **Downloaded** lists everything you've got.

TV programmes are saved as `.mp4` (in `Videos\iPlayer` to start with) and radio programmes as `.m4a` (in `Music\BBC Sounds`), each in a folder named after the programme. Settings changes all of that.

If a download fails, pick it and press **What happened** to see what get_iplayer said. The usual reasons are that the programme has just left iPlayer, isn't ready yet, or the BBC thinks you're outside the UK (a VPN can cause that). A newer get_iplayer often helps when the BBC changes something.

## ⚙️ Configuration

**Where settings live:** everything iPlayer Downloader stores is in `%APPDATA%\iPlayer Downloader\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

- `settings.json`: download folders, quality, subtitles, downloads at once, where get_iplayer is, the get_iplayer check, the look and the window.
- `following.json`: the programmes you follow.
- `queue.json`: downloads still waiting when the app was closed.
- `Pictures\`: programme pictures, kept for 60 days so the lists show at once.
- `iPlayer Downloader.log`: what was downloaded and anything that went wrong.

get_iplayer keeps its own programme lists and download history in `%USERPROFILE%\.get_iplayer\`, shared with get_iplayer on the command line, so a programme downloaded either way counts as got.

**What goes over the internet:** get_iplayer talks to the BBC for the programme lists and the programmes. The app fetches programme pictures and episode details from the BBC, and checks get_iplayer's GitHub page once a day for a newer version (you can turn that off). Nothing about you is sent anywhere.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

get_iplayer is a separate program by its own authors, under the GPL-3.0 licence; it isn't included here. This app is not made by, or connected with, the BBC. BBC, BBC iPlayer and BBC Sounds are trade marks of the British Broadcasting Corporation.

Created by Jason Rhodes, built with Claude (Anthropic).
