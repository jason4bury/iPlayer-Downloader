# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.06] - 2026-12-28

### Added
- **F1** opens Help, like the other Home apps. The Help button says so when you point at it.

## [1.05] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Finding, Downloading and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.04] - 2026-12-26

### Changed
- Tidy-up behind the scenes: the places where the app quietly carries on after a harmless hiccup (for example a picture that isn't really a picture) are now explained in the code. Nothing changes in how the app works.
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

## [1.03] - 2026-12-25

### Changed
- **Help** now names every button: What's get_iplayer?, Not now, get_iplayer's website and the "Check for a newer get_iplayer once a day" tick.

## [1.02] - 2026-12-13

### Changed
- Choosing a folder now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.01] - 2026-12-04

### Changed
- Help names Download all, Open on the BBC, and the get_iplayer buttons in Settings (Change folder..., Find it again, Check for a newer one now).

## [1.00] - 2026-12-03
First release.

### Added
- TV and Radio lists of every programme that can be downloaded now (from get_iplayer), with pictures, Find with Clear, a channel list, Newest first / A to Z / Leaving soon, Hide ones I've got, and Refresh.
- Programme details: big picture, episode, channel, length, when it was shown and leaves iPlayer, and the description.
- All episodes: every episode of a series the BBC has now, older ones included (Episodes tab, Download all).
- Get from a link: download from a BBC iPlayer or BBC Sounds web address, one episode or a whole series.
- Downloads queue with progress, speed and time left; Stop (removes the part-done files), Try again, What happened, Play, Show in folder, Clear finished; up to three at once; waiting downloads carry on next time.
- Following: follow programmes, see all their episodes, Get new ones, and optionally get them by itself when the app opens.
- Downloaded: everything in get_iplayer's download history, with Play, Show in folder and Download again.
- Settings: TV and radio folders, a folder for each programme, TV quality (up to 1080p) and radio quality (up to 320k), subtitles (.srt, or inside the video too), downloads at once, get_iplayer's folder and the daily check.
- Finds get_iplayer by itself; if it's missing, Install get_iplayer fetches the newest Windows installer from get_iplayer's GitHub page, checks its SHA-256 and starts it; a daily check offers newer versions.
- GOT IT, IN QUEUE and LEAVING SOON marks, keys (Enter, Delete, Ctrl+F), remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.
