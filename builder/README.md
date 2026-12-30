# Gemini as a package that updates itself

Google makes the Gemini desktop app for Windows and macOS. This project turns the Windows app into a normal package for
your system (`.rpm`, `.deb` or Arch's `.pkg.tar.zst`), **on your own computer**, straight from Google's own signed file.

It is not from Google and has nothing to do with Google. It contains nothing of Google's app and doesn't pass it on.

## How it works

The Windows app is an Electron app. Its program code is one file, `app.asar`, and that file also runs on Linux.

`build-gemini.sh`

1. asks Google's update service which version is current (the same question Google's own updater asks),
2. downloads it from Google and compares the SHA-256 checksum,
3. verifies the signature: it must be from **Google LLC**, lead to one fixed root certificate, and match the file,
4. takes out `app.asar`, **without changing a single byte**,
5. downloads the Electron version it was made for from the Electron project and compares the checksum,
6. adds `linux/linux.js`, which does the job of the small Windows helper program,
7. starts the result once, without a screen or internet, to see if it works,
8. makes the package.

The long steps show a progress bar. If a step fails, there is no package, and the version you have stays.

`gemini-desktop-update` does this whenever Google has a new version, and installs it. A timer runs it once a day. The build
runs as its own user without any rights; only the installation runs as root. When only our own part changed, nothing is downloaded. Two updates can't get in each other's way.

There are no patches to Google's code, so a new version normally needs no work here.

## Install

| System | Package | First install these |
|---|---|---|
| Fedora and systems based on it | `.rpm` | `sudo dnf install rpm-build systemd-rpm-macros` |
| openSUSE Tumbleweed | `.rpm` | `sudo zypper install rpm-build systemd-rpm-macros` |
| Debian 13, Ubuntu 24.04 or newer, and systems based on them (Linux Mint 22, ...) | `.deb` | nothing |
| Arch Linux and systems based on it | `.pkg.tar.zst` | `sudo pacman -S --needed base-devel`, and [osslsigncode](https://aur.archlinux.org/packages/osslsigncode) from the AUR |

Then make the builder package. Run this in this folder (`builder`). It sees by itself which kind your system needs, and prints the two commands to run next:

    bash packaging/make-builder.sh

The first of them installs the builder, and the second one (`sudo gemini-desktop-update`) builds and installs Gemini. That one
downloads around 520 MB and takes a few minutes. From then on, the updates come by themselves.

To remove both, remove the packages `gemini-desktop` and `gemini-desktop-builder` with your package manager.

## What works

- Window with your desktop's own buttons, on the side where you have them; light and dark mode follow the system
- Sign-in on Google's page inside the app, kept for the next start
- Tray icon, if your desktop shows them. Closing the window then only hides it. Without a tray, closing ends the app
- The keyboard shortcut (Alt+G). Under Wayland your desktop asks once if Gemini may have it
- Mini Chat, once Google has switched it on for your account. It's a small card in a bigger, see-through window. If you use an
  extension that rounds corners or adds shadows, tell it to leave out `gemini-desktop-mini`, or it shows the whole window
- Start at login (off until you turn it on), settings, microphone, downloads
- A notice when a new version was installed while Gemini is open

## What doesn't work

These need programs that Google makes for Windows only:

- Tasks with folders and programs on your computer, and controlling the computer
- "Speak to Window" (dictating into other programs)

"Disable shortcut in full-screen apps" is in the settings, but the switch does nothing here. Google's settings page still
speaks of Windows in some places. Crash reports to Google are off.

## Tested

With Gemini 1.29.3 (Google's normal version) and 1.30.5 (a preview version), Electron 45.7.0:

- GNOME 50 and 51 (stock, Ubuntu's, and one changed to look like macOS), KDE Plasma 6.6 (stock, dark, buttons on the left), all
  under Wayland, and a plain X11 screen
- Updating to a newer Gemini, going back, two updates at the same time and removing, on Fedora 45, Ubuntu 26.04 and 24.04, and
  with the package tools of openSUSE and Arch
- Refused as they should be: a damaged download, a changed file with a matching checksum, a file signed by someone else, an
  unsigned file, a wrong version number, and a version that doesn't start

These tests ran in virtual test systems without a connection to Google; Google's update service was replaced by a stand-in that
handed out Google's real files.

In containers with Fedora 45, Debian 13, Ubuntu 24.04, openSUSE Tumbleweed and Arch, with Gemini straight from Google: the
signature check, building, installing, updating our own part, starting without a screen, and removing.

On a real Fedora 45 laptop with GNOME: building, installing, signing in to Google, chat, Mini Chat, tray icon, settings,
microphone and the daily check for updates. Not tested yet: window sharing, and an NVIDIA graphics card.

## Files

| File | What it is |
| --- | --- |
| `build-gemini.sh` | builds the package |
| `linux/linux.js` | the Linux part of the app |
| `packaging/gemini-desktop-update` | checks for a new version and installs it, with `--check` and `--force` |
| `packaging/make-builder.sh` | makes the builder package from this folder |

License: MIT, for the files here. Google's app stays Google's.
