# Installing Neo Launcher

[Leer en español](INSTALACION.md)

The app's interface is in Spanish. In this guide, button names appear as they show in the app, with the English translation next to them.

## Before you start

- A Mac with Apple Silicon (Intel Macs are not supported).
- macOS 15.4 (Sequoia) or newer.
- A free Apple ID.
- About 10 GB free, plus the space for your games.
- An internet connection.

## 1. Install the app

1. Download `NeoLauncher.dmg` from [Releases](../../releases).
2. Open it and drag **Neo Launcher** to **Applications**.
3. Open Neo Launcher **from Applications**. If you had an older version in the Dock, the Dock icon may still point to it.
4. The first time, macOS blocks the app because it isn't signed with an Apple developer certificate. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.

## 2. Setup wizard

The first time you open the app, a 4-step wizard appears.

1. **Python.** If your Mac doesn't have Apple's command line developer tools, the wizard downloads a portable Python (about 20 MB). You don't have to do anything.
2. **Engine.** It comes inside the app and installs itself in 2 to 5 minutes. If your Mac doesn't have Apple's Rosetta 2 yet, macOS asks for your password to install it: Windows games need it.
3. **D3DMetal.** Apple doesn't allow it to be redistributed, so each user downloads it:
   1. Use the wizard's link to open Apple's Game Porting Toolkit page and sign in with your Apple ID.
   2. Download **Game Porting Toolkit 3.0** (`Game_Porting_Toolkit_3.0.dmg`). This is the tested version. Version 4 hasn't been tested yet.
   3. Back in the wizard, click **«Elegir el archivo descargado…»** (Choose the downloaded file…) and select the `.dmg`. You don't need to open it yourself.
4. **Steam.** The wizard creates a Windows "bottle" and installs Steam inside it. The first time, Steam updates itself (about 1 GB) and may hang when it restarts. Neo Launcher detects that and opens it again. Wait until the Steam sign-in window appears.

## 3. Sign in to Steam and Epic

Go to **«Ajustes»** (Settings) and install or sign in to Steam and Epic. When you see **«Conectado como…»** (Connected as…), you're ready to play.

## Troubleshooting

**"Neo Launcher can't be opened because Apple cannot check it for malicious software."**
Go to System Settings › Privacy & Security and click **Open Anyway**.

**"Neo Launcher is damaged and can't be opened."**
This happens with apps downloaded from the internet that aren't signed. Open Terminal and run:

```bash
xattr -dr com.apple.quarantine "/Applications/Neo Launcher.app"
```

Then open the app again.

**«No pude crear la botella» (Couldn't create the bottle) or «código -11» while installing Steam.**
Version 2.1 had a bug on macOS versions older than 27. Install 2.1.1 or newer: first quit Neo Launcher, delete the `NeoEngine` folder in your home folder and the app in Applications, then install it again.

**The D3DMetal step fails.**
- Make sure the file is Apple's original **Game Porting Toolkit 3.0** `.dmg`.
- In Finder, eject any "Game Porting Toolkit" or "Evaluation environment" disks left over from earlier attempts, then choose the file again.
- If it says «Operación no permitida» (Operation not permitted), make sure you have the latest release of Neo Launcher.

**«Falta espacio» (Not enough space).**
While it installs, the engine needs about four times the size of its file. Free up space and try again.

**Steam stays stuck on its update or shows a blank window.**
Wait a few minutes: Neo Launcher restarts it on its own. If it's still stuck after 15 minutes, quit Neo Launcher and open it again.

**A game doesn't start.**
Check its compatibility badge. Games with kernel-level anti-cheat don't work on a Mac. If it should work, go to **«Ajustes» › «Ayuda» › «Crear informe»** (Settings › Help › Create report) and open an issue with the `.zip` attached, or email it to neoengine.launcher@gmail.com.

**The Mac slows down or freezes while playing.**
On Macs with 8 GB of RAM, close browsers, Xcode and other heavy apps before you play.

## Logs

Setup logs are saved in `~/NeoEngine/logs/`:

| File | Step |
|---|---|
| `setup_motor.log` | Engine |
| `setup_d3dmetal.log` | D3DMetal |
| `setup_steam.log` | Steam |

## Uninstall

1. Quit Neo Launcher and drag it from Applications to the Trash.
2. Delete the `~/NeoEngine` folder. **Warning:** it holds your installed games and your Steam bottle.
3. Optional:
   - `~/Library/Application Support/CS2Launcher`: launcher settings.
   - `~/.config/legendary`: your Epic session. Other apps that use legendary share this folder.
   - The game shortcuts on your Desktop.
