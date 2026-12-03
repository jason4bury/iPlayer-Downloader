@echo off
rem iPlayer Downloader - double-click to start it.
rem Each time, this makes (or refreshes) the iPlayer Downloader shortcut in this folder and in the Start menu,
rem then starts iPlayer Downloader from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start iPlayer Downloader without a console window.
rem The execution-policy bypass applies to iPlayer Downloader's own run only; no Windows settings are changed.
rem If iPlayer Downloader doesn't open, run   "iPlayer Downloader.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0iPlayer-Downloader.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-iPlayerDownloaderShortcut.ps1" -Launch
if errorlevel 1 pause
