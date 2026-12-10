# Neo Launcher

**Play Windows games from Steam and Epic on Apple Silicon Macs. Free and open source.**

[Leer en español](README.es.md) · [Website](https://44pj95ptcs-stack.github.io/neo-launcher/) · [☕ Buy me a coffee](https://cafecito.app/neo-engine)

Neo Launcher is a native macOS app that installs, manages and launches Windows games through its own game engine, **NeoEngine**: Wine built from CodeWeavers' CrossOver source code, plus Apple's D3DMetal to translate DirectX 11 and 12 to Metal. You don't need a CrossOver license or the Terminal.

> Independent project. Not affiliated with or endorsed by Apple, Valve, Epic Games or CodeWeavers.
>
> **Note:** the app's interface is currently in Spanish.

## Features

- **Native app** built with SwiftUI. It has no web interface and stays light on resources.
- **NeoEngine:** Wine (CrossOver 26.3 source) + D3DMetal + MSync, with a fix that lets the Steam and Epic web helpers run.
- **Steam and Epic in one library:** the games on your Mac, plus (once you sign in) the games you own but haven't downloaded yet. Epic support uses [legendary](https://github.com/derrod/legendary).
- **Store:** browse Steam and Epic deals.
- **Downloads** with pause and cancel. They keep going even if you close the app.
- **Per-game settings:** MetalFX upscaling, FPS HUD, sync mode and launch arguments.
- **Compatibility info:** badges, crash detection, and filtering of games whose anti-cheat can't run on a Mac (data from [AreWeAntiCheatYet](https://areweanticheatyet.com)).
- **Desktop shortcuts** for your games.
- **Support report:** one button creates a `.zip` with the logs to attach to bug reports.
- **First-run setup wizard:** no Terminal needed.

## Tested games

| Game | Store | Status |
|---|---|---|
| Counter-Strike 2 | Steam | Works |
| Grand Theft Auto V Enhanced | Epic | Works |
| Assetto Corsa | Steam | Works. Its original menu doesn't run under Wine, so Neo Launcher starts the race directly. |

Tested on a MacBook Neo (A18 Pro, 8 GB RAM) running macOS 27. The engine is built to run on macOS 15.4 or newer, but older versions haven't been tested on a real Mac yet. Reports are welcome.

## Requirements

- A Mac with **Apple Silicon** (M1 or newer, or MacBook Neo). Intel Macs are not supported, because D3DMetal needs Apple Silicon.
- **macOS 15.4 (Sequoia) or newer.**
- A free **Apple ID**, to download the Game Porting Toolkit from Apple.
- About **10 GB free** for the engine and Steam, plus the space for your games.
- An internet connection during setup.

## Install

1. Download `NeoLauncher.dmg` from [Releases](../../releases).
2. Open it and drag **Neo Launcher** to **Applications**.
3. Open it from Applications. The first time, macOS will block it because the app isn't signed with an Apple developer certificate. Go to **System Settings › Privacy & Security** and click **Open Anyway**.
4. Follow the 4-step setup wizard.

Full step-by-step guide and troubleshooting: **[INSTALL.md](INSTALL.md)**.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`), Homebrew and Rosetta 2. `bash neo_engine.sh doctor` checks everything without installing anything.

```bash
bash neo_engine.sh build     # builds NeoEngine in ~/NeoEngine from CrossOver's Wine source (1–2 hours)
bash neo_engine.sh gptk ~/Downloads/Game_Porting_Toolkit_3.0.dmg   # adds D3DMetal to the engine
bash build.sh                # builds Neo Launcher.app next to these files
```

If the build says the Xcode license hasn't been accepted, run `sudo xcodebuild -license accept` first.

Files:

```
cs2_launcher.py       Python backend: games, downloads, setup wizard and packaging
NeoLauncher.swift     Native app (SwiftUI)
neo-launcher          App startup script
neo_engine.sh         Builds NeoEngine (Wine + fixes), installs D3DMetal, creates bottles
stub_epic.c           Helper for GTA V (Epic)
build.sh              Builds Neo Launcher.app from these files
Info.plist            App bundle settings
AppIcon.icns          App icon
```

## Limitations

- Games with kernel-level anti-cheat (for example, Valorant or Fortnite) don't work with any Wine engine. Neo Launcher hides them or offers to play them in the cloud.
- Not every Windows game runs. Check the compatibility badge before downloading.
- On Macs with 8 GB of RAM, close other apps (browsers, Xcode) while you play.
- The app isn't notarized by Apple yet, which is why you need the "Open Anyway" step.

## Licenses

- **Neo Launcher** (app, Python backend and scripts): GPL-3.0-or-later. See [LICENSE](LICENSE).
- **NeoEngine** is Wine, built from CodeWeavers' CrossOver source: LGPL-2.1-or-later. The patches applied by `neo_engine.sh` are under the same license. Every release includes the full source code (`NeoLauncher-codigo-fuente.zip`).
- **D3DMetal / Game Porting Toolkit** belongs to Apple and is **not included**. Each user downloads it from Apple with their own Apple ID, under Apple's license terms.
- **legendary** (Epic client): GPL-3.0.
- Steam, Epic Games and all game names are trademarks of their respective owners.

## Support the project

Neo Launcher is free and will stay free. If it helps you, you can buy me a coffee on Cafecito: it helps test more games and pay for the Apple Developer membership to sign the app, so it opens without the "Open Anyway" step. Donating unlocks nothing: every feature is for everyone.

☕ **[cafecito.app/neo-engine](https://cafecito.app/neo-engine)** (Cafecito accepts payments from Argentina) · It's also in the app: **Ajustes › Apoyar Neo Launcher**.

## Contributing

Bug reports and pull requests are welcome. When you report a bug, attach the support report: in the app, go to **Ajustes › Ayuda › «Crear informe»** (Settings › Help › Create report). It saves a `.zip` with the logs, without passwords. Check its contents before posting it publicly.

Contact: **neoengine.launcher@gmail.com**
