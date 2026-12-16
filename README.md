# Gemini — Native Linux Desktop Client

Google ships a Windows desktop client for Gemini (Electron app). This project runs
that app's own code natively on Linux — no Wine, no Windows compatibility layer.

## How it works

The Windows installer is an Electron application. Its entire UI and business logic
live in a standard Electron bundle (`resources/app.asar`, plain JavaScript); the only
Windows-specific parts are a small native addon (`gemini_native.node`) and a couple of
helper executables. Google's code detects the missing addon and **falls back to pure
JS/Electron implementations** for every feature, which makes a native Linux port
possible:

```
gemini-native/
├── app/            # the app's own JS bundle, extracted from the Windows installer
│   ├── package.json
│   ├── src/        # main process, preloads, UI overlays (main.js = entry point)
│   └── assets/     # icon, fonts
├── runtime/        # stock Electron for Linux (from github.com/electron/electron)
│   └── electron
└── gemini-native.sh
```

`gemini-native.sh` simply launches stock Electron against the app directory:

```sh
exec ./runtime/electron app --no-sandbox "$@"
```

The only app-code change is a two-line guard in `app/src/main.js` that disables the
Windows-only helper named-pipe client (`Google.Gemini.AppLauncher`) on non-Windows
platforms, removing a harmless retry loop from the logs. Backup of the original:
`app/src/main.js.pre-pipefix`. Everything else is unmodified. Sign-in, chat, streaming, settings, minichat, etc. all run
through Chromium's own networking stack — the certificate problems that plague the
app under Wine do not exist here.

## Setup

1. Copy `app/` from any Gemini Windows install (`resources/app.asar`, extracted with
   `npx asar extract`), or use the extracted copy included here.
2. Download a Linux Electron build matching the app's major version and unpack it
   into `runtime/`:

   ```sh
   curl -LO https://github.com/electron/electron/releases/download/v45.8.0/electron-v45.8.0-linux-x64.zip
   python3 -c "import zipfile; zipfile.ZipFile('electron-v45.8.0-linux-x64.zip').extractall('runtime')"
   chmod +x runtime/electron
   ```

3. Run `./gemini-native.sh`, or install the desktop entry:

   ```sh
   cp Gemini.desktop ~/Desktop/   # adjust paths inside the file first
   ```

## Verified on (2026-12-16)

- App window loads `https://gemini.google.com/app` (loading screen served through the
  app's own `app://bundle` protocol handler works).
- Google sign-in completes and **persists across restarts** (profile in
  `~/.config/gemini/`).
- Authenticated backend calls succeed (per-account Mendel flag sync,
  `gemini.google.com/app` → 200, `www.googleapis.com` → 200).
- Full chat history loads; chat inputs, images, WebGL2 (NVIDIA RTX 4060 via ANGLE)
  all functional.
- Settings JSON, flag cache, custom shortcuts (`Alt+G`) read/write correctly.

## Known limitations

- **`--no-sandbox`** is required for the same reason it is on many Linux Electron
  setups (chrome-sandbox setuid helper not installed). Install the sandbox helper and
  drop the flag if you prefer: `sudo chown root runtime/chrome-sandbox && sudo chmod 4755 runtime/chrome-sandbox`.
- `gemini_native.node` (Windows PE) is not loadable → the app logs
  *"gemini_native addon unavailable; Will use fallbacks"*. Affected: file-log rotation
  (logs go to stdout instead) and any feature Google implemented only in the addon.
  Everything UI-visible works through the JS fallbacks.
- Electron Crashpad is not initialized (helper is Windows-only); crash reporting is
  disabled, the app runs fine without it.
- The main process used to retry a Windows named pipe (`\.\pipe\Google.Gemini.AppLauncher`)
  in the background; this is now disabled on Linux by the `main.js` guard described
  above.
- Auto-update is a no-op (there's no Linux update server) — update by refreshing
  `app/` from a newer Windows install.

## Legal note

`app/` contains Google's proprietary code extracted from the official Windows
installer for interoperability/personal use. It is not MIT-licensed; do not
redistribute the `app/` directory publicly without Google's permission. The
launcher scripts in this repo are free to share.
