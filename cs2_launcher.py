#!/usr/bin/env python3
"""
cs2_launcher.py  —  V1.9
========================
Launcher + optimizador competitivo para Counter-Strike 2 (Windows x64, DX11 -> D3DMetal)
en macOS / Apple Silicon (pensado para MacBook Neo con A18 Pro). La botella Wine y Steam
viven en el disco interno.

* Solo librería estándar (compatible con el python3 3.9 de las Command Line Tools).
* Backends: CrossOver, Whisky o un Wine propio/GPTK (binario "wine"/"wine64" que elijas).

Uso:
    python3 cs2_launcher.py              # menú interactivo
    python3 cs2_launcher.py --launch     # lanza directo con la config guardada
    python3 cs2_launcher.py --diag       # diagnóstico de botella, pila gráfica, energía y memoria
    python3 cs2_launcher.py --dry-run    # muestra comando + variables, no ejecuta nada
    python3 cs2_launcher.py --write-cfg  # solo genera autoexec.cfg y cs2_video.txt
    python3 cs2_launcher.py --steam      # abre Steam visible (iniciar sesión / instalar CS2)

Config, logs y backups:  ~/Library/Application Support/CS2Launcher/
"""
from __future__ import annotations

import argparse
import base64
import datetime as _dt
import glob
import json
import os
import plistlib
import re
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time
import unicodedata
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

APP_NAME = "CS2 Launcher"
VERSION = "2.2.0"
CS2_APPID = "730"
CS2_DIRNAME = "Counter-Strike Global Offensive"

HOME = Path.home()
CONFIG_DIR = HOME / "Library" / "Application Support" / "CS2Launcher"
CONFIG_FILE = CONFIG_DIR / "config.json"
BACKUP_DIR = CONFIG_DIR / "backups"
WINE_LOG = Path.home() / "NeoEngine" / "logs" / "wine_steam.log"

# --- Rutas conocidas de los backends -------------------------------------------------
CROSSOVER_APP = Path("/Applications/CrossOver.app")
CX_ROOT = CROSSOVER_APP / "Contents" / "SharedSupport" / "CrossOver"
CX_WINE = CX_ROOT / "bin" / "wine"
CX_BOTTLES = HOME / "Library" / "Application Support" / "CrossOver" / "Bottles"
CX_D3DMETAL = CX_ROOT / "lib64" / "apple_gptk" / "external" / "D3DMetal.framework"

WHISKY_LIBS = HOME / "Library" / "Application Support" / "com.isaacmarovitz.Whisky" / "Libraries"
WHISKY_WINE_BIN = WHISKY_LIBS / "Wine" / "bin"
WHISKY_D3DMETAL = WHISKY_LIBS / "Wine" / "lib" / "external" / "D3DMetal.framework"
WHISKY_CONTAINER = HOME / "Library" / "Containers" / "com.isaacmarovitz.Whisky"

GPTK_CANDIDATES = [
    Path("/usr/local/opt/game-porting-toolkit/bin/wine64"),
    Path("/opt/homebrew/opt/game-porting-toolkit/bin/wine64"),
]

# Motor propio (Wine compilado desde el código de CrossOver) en ~/NeoEngine
def _wine_unsafe(path: str) -> bool:
    """Windows borra el punto (o espacio) final de cada carpeta de una ruta: para Wine,
    «/Users/juan./NeoEngine» es «/Users/juan/NeoEngine», que no existe. Pasa con carpetas de
    usuario que terminan en punto: kernel32 no carga (c0000135) y Steam no instala («código 53»)."""
    return any(c not in ("", ".", "..") and c[-1] in ". " for c in path.split("/"))


WINE_UNSAFE_HOME = _wine_unsafe(str(HOME))


def _neo_root() -> Path:
    """~/NeoEngine, o, si la carpeta de usuario no le sirve a Wine, /Users/Shared/NeoEngine-<uid>
    con ~/NeoEngine como enlace (la app y el usuario lo siguen viendo en el mismo lugar)."""
    base = HOME / "NeoEngine"
    if not WINE_UNSAFE_HOME:
        return base
    alt = Path("/Users/Shared") / ("NeoEngine-%d" % os.getuid())
    try:
        if not base.is_symlink():
            if base.is_dir() and not alt.exists():
                os.rename(str(base), str(alt))            # mismo disco: instantáneo, nada se copia
            else:
                alt.mkdir(exist_ok=True)
                if base.is_dir():
                    for child in list(base.iterdir()):
                        dest = alt / child.name
                        if not dest.exists() and not dest.is_symlink():
                            os.rename(str(child), str(dest))
                    base.rmdir()                          # si quedó algo adentro, falla y se usa alt igual
            os.symlink(str(alt), str(base))
    except OSError:
        pass
    try:
        os.chmod(str(alt), 0o700)                         # solo para este usuario (hay sesiones de Steam/Epic)
    except OSError:
        pass
    return alt if alt.is_dir() else base


NEO_ROOT = _neo_root()
NEO_BOTTLES = NEO_ROOT / "bottles"

# Tabla de resoluciones -> (ancho, alto, setting.aspectratiomode)  [0=4:3, 1=16:9, 2=16:10]
RES_PRESETS = {
    "1280x800": (1280, 800, "2"),   # 16:10 nativo de la MacBook Neo
    "1280x960": (1280, 960, "0"),   # 4:3 "estirada"
}
FSR_MAP = {"off": "0", "ultra": "1", "quality": "2", "balanced": "3", "performance": "4"}

DEFAULT_CONFIG: Dict[str, Any] = {
    "bottle_path": "",             # prefijo Wine (contiene drive_c)
    "steam_dir": "",               # carpeta con steam.exe (ruta Unix)
    "backend": "auto",             # auto | crossover | whisky | custom
    "wine_bin": "",                # binario wine para 'custom' (tu motor propio / GPTK)
    "sync_mode": "msync",          # msync | esync | none
    "metal_hud": False,            # MTL_HUD_ENABLED=1
    "retina_mode": False,          # False => RetinaMode=n (sin render a doble resolución)
    "capture_displays": False,     # CaptureDisplaysForFullscreen=y (fullscreen "exclusivo")
    "avx": False,                  # ROSETTA_ADVERTISE_AVX=1 (solo si CS2 crashea al abrir)
    "fps_max": 120,
    "fps_max_ui": 60,
    "max_ping": 80,
    "sensitivity": "",             # vacío = no se toca tu sensibilidad
    "resolution": "nativa",        # nativa (la del escritorio, sin cambio de modo) | 1280x800 | 1280x960 | AnchoxAlto
    "fsr": "quality",              # off | ultra | quality | balanced | performance
    "fullscreen": True,            # (compatibilidad) usar "display_mode"
    "display_mode": "sin bordes",  # sin bordes (recomendado en Mac) | exclusiva | ventana
    "deprioritize_webhelper": True,
    "apply_cfg_on_launch": True,   # regenera autoexec/cs2_video antes de cada lanzamiento
    "kill_steam_on_exit": False,
    "launch_mode": "applaunch",    # applaunch (recomendado) | url (steam://rungameid/730)
    "steam_no_update": True,       # arranca Steam sin su actualizador (se cae en NeoEngine)
    "extra_game_args": "",
    "extra_env": "",               # variables extra "CLAVE=valor CLAVE2=valor" (p. ej. las de tu motor)
    "steam_overlay_off": True,     # apaga el overlay de Steam en CS2 (engancha cada Present de D3DMetal)
    "force_game_mode": True,       # fuerza el Modo Juego de macOS (wine no es un .app y no lo activa solo)
    "disable_awdl": False,         # apaga awdl0 (AirDrop/Continuidad) mientras jugás: menos picos de ping en Wi-Fi
    "renderer": "d3d11",           # d3d11 (D3DMetal) | vulkan (MoltenVK), para comparar
    "close_heavy_apps": True,      # antes de jugar, ofrece cerrar apps que usan >300 MB (siempre pregunta)
    "session_monitor": True,       # mide memoria, swap, CPU y calor durante la partida
    "reopen_launcher": True,       # al cerrar el juego vuelve a abrir el launcher (y pregunta cómo anduvo)
}

# =====================================================================================
#  Utilidades de consola
# =====================================================================================
USE_COLOR = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None


def _c(txt: str, code: str) -> str:
    return "\033[%sm%s\033[0m" % (code, txt) if USE_COLOR else txt


def ok(msg: str) -> None:
    print(_c("  ✔ ", "32;1") + msg)


def warn(msg: str) -> None:
    print(_c("  ⚠ ", "33;1") + msg)


def bad(msg: str) -> None:
    print(_c("  ✖ ", "31;1") + msg)


def info(msg: str) -> None:
    print(_c("  • ", "36") + msg)


def title(msg: str) -> None:
    print("\n" + _c("━━ " + msg + " " + "━" * max(3, 60 - len(msg)), "35;1"))


def ask(prompt: str, default: str = "") -> str:
    suffix = (" [%s]" % default) if default else ""
    try:
        val = input(_c("  ? ", "34;1") + prompt + suffix + ": ").strip()
    except EOFError:
        val = ""
    return val or default


GUI_MODE = False   # True cuando lo abre la app CS2.app (sin Terminal): preguntas = diálogos nativos


def _osa(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def notify(msg: str, subtitle: str = "") -> None:
    """Notificación nativa de macOS (solo en modo app)."""
    if not GUI_MODE:
        return
    script = "display notification %s with title %s" % (_osa(msg), _osa("Neo Launcher"))
    if subtitle:
        script += " subtitle %s" % _osa(subtitle)
    run(["osascript", "-e", script], timeout=10)


def gui_alert(msg: str, detail: str = "") -> None:
    if GUI_MODE:
        run(["osascript", "-e", "display alert %s message %s as warning" % (_osa(msg), _osa(detail))], timeout=300)


def gui_confirm(prompt: str, default: bool) -> bool:
    script = ('button returned of (display dialog %s buttons {"No", "Sí"} default button %s '
              'with title "Neo Launcher" giving up after 120)') % (_osa(prompt), _osa("Sí" if default else "No"))
    rc, out, _ = run(["osascript", "-e", script], timeout=130)
    if rc != 0 or not out.strip():
        return default
    return out.strip() == "Sí"


def confirm(prompt: str, default: bool = False) -> bool:
    if GUI_MODE:
        return gui_confirm(prompt, default)
    d = "S/n" if default else "s/N"
    ans = ask("%s (%s)" % (prompt, d)).lower()
    if not ans:
        return default
    return ans in ("s", "si", "sí", "y", "yes")


def now_stamp() -> str:
    return _dt.datetime.now().strftime("%Y%m%d-%H%M%S")


def run(cmd: List[str], timeout: int = 30, env: Optional[Dict[str, str]] = None) -> Tuple[int, str, str]:
    """Ejecuta un comando y devuelve (rc, stdout, stderr) sin lanzar excepciones."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        return p.returncode, p.stdout, p.stderr
    except FileNotFoundError:
        return 127, "", "no encontrado: %s" % cmd[0]
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    except Exception as e:  # noqa: BLE001
        return 1, "", str(e)


def is_macos() -> bool:
    return sys.platform == "darwin"


# =====================================================================================
#  Configuración
# =====================================================================================
def load_config() -> Dict[str, Any]:
    cfg = dict(DEFAULT_CONFIG)
    if CONFIG_FILE.exists():
        try:
            cfg.update(json.loads(CONFIG_FILE.read_text(encoding="utf-8")))
        except (ValueError, OSError):
            warn("config.json corrupto: se usan valores por defecto.")
    if WINE_UNSAFE_HOME:          # rutas guardadas antes de mover NeoEngine a /Users/Shared (ver _neo_root)
        prefix = str(HOME / "NeoEngine") + "/"
        for k, v in list(cfg.items()):
            if isinstance(v, str) and v.startswith(prefix):
                cfg[k] = str(NEO_ROOT / v[len(prefix):])
    return cfg


def save_config(cfg: Dict[str, Any]) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    CONFIG_FILE.write_text(json.dumps(cfg, indent=2, ensure_ascii=False), encoding="utf-8")


def write_with_backup(path: Path, content: str, encoding: str = "utf-8") -> str:
    """Escritura atómica; si el archivo existía y cambia, guarda un backup con fecha."""
    path.parent.mkdir(parents=True, exist_ok=True)
    note = "nuevo"
    if path.exists():
        old = path.read_text(encoding=encoding, errors="replace")
        if old == content:
            return "sin cambios"
        BACKUP_DIR.mkdir(parents=True, exist_ok=True)
        bak = BACKUP_DIR / ("%s.%s.bak" % (path.name, now_stamp()))
        shutil.copy2(str(path), str(bak))
        note = "backup en %s" % bak
    tmp = path.with_name(path.name + ".tmp")
    with open(str(tmp), "w", encoding=encoding, newline="") as fh:
        fh.write(content)
    os.replace(str(tmp), str(path))
    return note


# =====================================================================================
#  Botellas, Steam y CS2
# =====================================================================================
def is_bottle(path: Path) -> bool:
    return (path / "drive_c").is_dir() and ((path / "user.reg").exists() or (path / "system.reg").exists())


def bottle_broken(path: Path) -> bool:
    """Botella a medio crear (wineboot se cortó): parece botella pero no tiene kernel32."""
    return is_bottle(path) and not (path / "drive_c" / "windows" / "system32" / "kernel32.dll").exists()


def set_aside_broken_bottle(path: Path, say: Any = None) -> None:
    """La aparta (no la borra) para que se cree de nuevo."""
    if not bottle_broken(path):
        return
    dest = path.with_name("%s.rota-%s" % (path.name, time.strftime("%Y%m%d-%H%M%S")))
    try:
        os.rename(str(path), str(dest))
        if say:
            say("La botella «%s» había quedado a medio crear: la aparté y creo una nueva." % path.name)
    except OSError:
        pass


def bottle_kind(path: Path) -> str:
    if (path / "cxbottle.conf").exists():
        return "crossover"
    if (path / "Metadata.plist").exists():
        return "whisky"
    return "custom"


def known_bottles() -> List[Path]:
    out: List[Path] = []
    for base in (NEO_BOTTLES, CX_BOTTLES, WHISKY_CONTAINER / "Bottles"):
        if base.is_dir():
            out += [p for p in base.iterdir() if p.is_dir() and is_bottle(p)]
    vm = WHISKY_CONTAINER / "BottleVM.plist"
    if vm.exists():
        try:
            data = plistlib.loads(vm.read_bytes())
        except Exception:  # noqa: BLE001
            data = None

        def walk(o: Any) -> None:
            if isinstance(o, dict):
                for v in o.values():
                    walk(v)
            elif isinstance(o, list):
                for v in o:
                    walk(v)
            elif isinstance(o, str) and o.startswith("file://"):
                p = Path(urllib.parse.unquote(urllib.parse.urlparse(o).path))
                if is_bottle(p):
                    out.append(p)
        walk(data)
    uniq: List[Path] = []
    for p in out:
        if p.resolve() not in [u.resolve() for u in uniq]:
            uniq.append(p)
    return uniq


def find_steam_dir(bottle: Path) -> Optional[Path]:
    for sub in ("Program Files (x86)/Steam", "Program Files/Steam"):
        cand = bottle / "drive_c" / sub
        if (cand / "steam.exe").exists():
            return cand
    return None


def win_to_unix(bottle: Path, winpath: str) -> Optional[Path]:
    """Convierte 'D:\\SteamLibrary' a ruta Unix usando bottle/dosdevices."""
    m = re.match(r"^([a-zA-Z]):[\\/]*(.*)$", winpath.strip())
    if not m:
        return Path(winpath) if winpath.startswith("/") else None
    drive, rest = m.group(1).lower(), m.group(2).replace("\\", "/")
    dd = bottle / "dosdevices" / ("%s:" % drive)
    if dd.exists():
        base = Path(os.path.realpath(str(dd)))
    elif drive == "c":
        base = bottle / "drive_c"
    else:
        return None
    return base / rest if rest else base


_VDF_TOKEN = re.compile(r'"((?:[^"\\]|\\.)*)"|([{}])|(//[^\n]*)', re.S)


def _vdf_unescape(s: str) -> str:
    return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), s)


def parse_vdf(text: str) -> Dict[str, Any]:
    root: Dict[str, Any] = {}
    stack: List[Dict[str, Any]] = [root]
    key: Optional[str] = None
    for m in _VDF_TOKEN.finditer(text):
        s, brace, comment = m.groups()
        if comment is not None:
            continue
        if brace == "{":
            new: Dict[str, Any] = {}
            stack[-1][key if key is not None else ""] = new
            stack.append(new)
            key = None
        elif brace == "}":
            if len(stack) > 1:
                stack.pop()
            key = None
        else:
            val = _vdf_unescape(s)
            if key is None:
                key = val
            else:
                stack[-1][key] = val
                key = None
    return root


def steam_libraries(bottle: Path, steam_dir: Path) -> List[Path]:
    libs = [steam_dir]
    vdf = steam_dir / "steamapps" / "libraryfolders.vdf"
    if vdf.exists():
        try:
            data = parse_vdf(vdf.read_text(encoding="utf-8", errors="replace"))
        except OSError:
            data = {}
        folders = data.get("libraryfolders") or data.get("LibraryFolders") or {}
        for v in folders.values():
            wp = v.get("path") if isinstance(v, dict) else (v if isinstance(v, str) and ":" in v else None)
            if wp:
                up = win_to_unix(bottle, wp)
                if up and up not in libs:
                    libs.append(up)
    return libs


def find_cs2_dir(bottle: Path, steam_dir: Path) -> Optional[Path]:
    for lib in steam_libraries(bottle, steam_dir):
        cand = lib / "steamapps" / "common" / CS2_DIRNAME
        if (cand / "game" / "csgo").is_dir():
            return cand
    return None


def userdata_cfg_dirs(steam_dir: Path) -> List[Tuple[str, Path]]:
    out = []
    ud = steam_dir / "userdata"
    if ud.is_dir():
        for acc in sorted(ud.iterdir()):
            if acc.is_dir() and acc.name.isdigit() and (acc / CS2_APPID).is_dir():
                out.append((acc.name, acc / CS2_APPID / "local" / "cfg"))
    return out


# Bits de StateFlags de los appmanifest de Steam
_SF_UPDATE_REQUIRED, _SF_INSTALLED, _SF_PAUSED = 2, 4, 512
_SF_BUSY = 256 | 1024 | 524288 | 1048576 | 2097152 | 4194304   # actualizando/descargando/instalando
SKIP_APPIDS = {"228980"}   # Steamworks Common Redistributables


def _vdf_int(d: Dict[str, Any], key: str) -> int:
    v = str(d.get(key, "0")).strip()
    return int(v) if v.isdigit() else 0


def scan_library(ctx: Dict[str, Any]) -> List[Dict[str, Any]]:
    """Juegos de Steam en todas las bibliotecas de la botella, con estado y progreso de descarga."""
    games: List[Dict[str, Any]] = []
    seen = set()
    if ctx.get("errors") or not ctx.get("steam_dir"):
        return games
    for lib in steam_libraries(ctx["bottle"], ctx["steam_dir"]):
        for mf in sorted((lib / "steamapps").glob("appmanifest_*.acf")):
            try:
                st = parse_vdf(mf.read_text(encoding="utf-8", errors="replace")).get("AppState", {})
            except OSError:
                continue
            appid = str(st.get("appid", "")).strip()
            if not appid or appid in SKIP_APPIDS or appid in seen:
                continue
            seen.add(appid)

            flags, to_dl, done = (_vdf_int(st, k) for k in ("StateFlags", "BytesToDownload", "BytesDownloaded"))
            if flags & _SF_BUSY:
                state = "downloading"
            elif flags & _SF_PAUSED:
                state = "paused"
            elif flags & _SF_UPDATE_REQUIRED:
                state = "update"
            elif flags & _SF_INSTALLED:
                state = "installed"
            else:
                state = "downloading" if to_dl else "unknown"
            games.append({
                "appid": appid,
                "name": str(st.get("name", "App %s" % appid)),
                "installdir": str(st.get("installdir", "")),
                "state": state,
                "size_gb": round(max(_vdf_int(st, "SizeOnDisk"), to_dl) / 1e9, 1),
                "progress": round(done / to_dl, 4) if to_dl and state != "installed" else None,
            })
    games.sort(key=lambda g: (g["appid"] != CS2_APPID, g["name"].lower()))
    return games


def game_process_running(installdir: str) -> bool:
    """¿Hay un proceso de Wine cuyo .exe vive en steamapps/common/<installdir>?"""
    if not installdir:
        return False
    rc, out, _ = run(["ps", "-axo", "args="], timeout=10)
    needles = [("\\common\\%s\\" % installdir).lower(), ("/common/%s/" % installdir).lower()]
    return any(n in line.lower() for line in out.splitlines() for n in needles)


# =====================================================================================
#  Backend Wine / D3DMetal
# =====================================================================================
def whisky_wine() -> Optional[Path]:
    for name in ("wine64", "wine"):
        p = WHISKY_WINE_BIN / name
        if p.exists():
            return p
    return None


def _walk_limited(root: Path, max_depth: int):
    """os.walk con límite de profundidad (para no recorrer todo el árbol de compilación)."""
    base = str(root).rstrip("/").count("/")
    for dirpath, dirnames, files in os.walk(str(root)):
        if dirpath.rstrip("/").count("/") - base >= max_depth:
            dirnames[:] = []
        dirnames[:] = [d for d in dirnames if not d.startswith(".") and d not in ("src", "bottles", "logs")]
        yield Path(dirpath), dirnames, files


def neo_engine_wine() -> Optional[Path]:
    """Busca el binario wine/wine64 del motor propio en ~/NeoEngine/{engine,build}/**/bin/."""
    for sub in ("engine", "build"):
        root = NEO_ROOT / sub
        if not root.is_dir():
            continue
        found: List[Path] = []
        for d, _dirs, files in _walk_limited(root, 4):
            if d.name == "bin":
                for name in ("wine", "wine64"):
                    if name in files and os.access(str(d / name), os.X_OK):
                        found.append(d / name)
        if found:
            found.sort(key=lambda p: (len(p.parts), p.name != "wine"))  # el menos profundo primero
            return found[0]
    return None


def resolve_backend(cfg: Dict[str, Any], bottle: Path) -> str:
    b = cfg.get("backend", "auto")
    if b != "auto":
        return b
    if cfg.get("wine_bin"):
        return "custom"
    if str(bottle.resolve()).startswith(str(NEO_ROOT.resolve()) + "/") and neo_engine_wine():
        return "custom"   # botella de NeoEngine → su propio motor
    kind = bottle_kind(bottle)
    if kind == "crossover" and CX_WINE.exists():
        return "crossover"
    if kind == "whisky" and whisky_wine():
        return "whisky"
    if CX_WINE.exists():
        return "crossover"
    if whisky_wine():
        return "whisky"
    return "custom"


def wine_base_cmd(cfg: Dict[str, Any], backend: str, bottle: Path) -> List[str]:
    if backend == "crossover":
        return [str(CX_WINE), "--bottle", bottle.name]
    if backend == "whisky":
        w = whisky_wine()
        return [str(w)] if w else []
    wb = cfg.get("wine_bin") or ""
    if not wb:
        neo = neo_engine_wine()
        if neo:
            wb = str(neo)
    if not wb:
        for g in GPTK_CANDIDATES:
            if g.exists():
                wb = str(g)
                break
    return [wb] if wb else []


def d3dmetal_location(cfg: Dict[str, Any], backend: str) -> Optional[Path]:
    if backend == "crossover":
        return CX_D3DMETAL
    if backend == "whisky":
        return WHISKY_D3DMETAL
    base = wine_base_cmd(cfg, backend, Path("."))
    if not base:
        return None
    root = Path(base[0]).resolve().parent.parent
    candidates = [root / "lib" / "external", root / "lib64" / "apple_gptk" / "external",
                  root / "lib" / "apple_gptk" / "external"]
    for c in candidates:
        if (c / "D3DMetal.framework").exists():
            return c / "D3DMetal.framework"
    # Motor propio: el framework puede estar en ~/NeoEngine/deps/…
    for top in (NEO_ROOT / "deps", NEO_ROOT / "engine"):
        if top.is_dir():
            for d, dirs, _files in _walk_limited(top, 5):
                if "D3DMetal.framework" in dirs:
                    return d / "D3DMetal.framework"
    return candidates[0] / "D3DMetal.framework"


def build_env(cfg: Dict[str, Any], backend: str, bottle: Path) -> Dict[str, str]:
    """Variables que forzamos. Devuelve SOLO las nuestras (se mezclan con os.environ al lanzar)."""
    e: Dict[str, str] = {"WINEDEBUG": "-all"}                 # sin logging de Wine = menos CPU
    if backend == "crossover":
        e["CX_BOTTLE_PATH"] = str(bottle.parent)              # permite botellas fuera de ~/Library
        e["CX_GRAPHICS_BACKEND"] = "d3dmetal"                 # = "Graphics: D3DMetal" en la UI
        e["WINED3DMETAL"] = "1"                               # clave usada por versiones anteriores
    else:
        e["WINEPREFIX"] = str(bottle)
        # NeoEngine: GnuTLS (red/TLS), FreeType (fuentes) y libvulkan viven en ~/NeoEngine/deps/lib,
        # igual que en wine_env() de neo_engine.sh. Sin esto Steam corre sin cifrado ni fuentes.
        base = wine_base_cmd(cfg, backend, bottle)
        if base and str(Path(base[0]).resolve()).startswith(str(NEO_ROOT.resolve()) + "/"):
            e["DYLD_FALLBACK_LIBRARY_PATH"] = "%s:/usr/lib" % (NEO_ROOT / "deps" / "lib")
    # D3DMetal: forzamos las DLL "builtin" (las de D3DMetal) aunque haya un DXVK nativo en system32.
    overrides = "dxgi,d3d11,d3d12,d3d10core=b"
    user_ovr = os.environ.get("WINEDLLOVERRIDES", "")
    e["WINEDLLOVERRIDES"] = overrides + (";" + user_ovr if user_ovr else "")
    mode = cfg.get("sync_mode", "msync")
    if mode == "msync":
        e["WINEMSYNC"] = "1"
        # D3DMetal mira WINEESYNC para elegir su ruta de sincronización; Whisky también lo
        # define junto con MSync para que D3DMetal no se rompa.
        e["WINEESYNC"] = "1"
    elif mode == "esync":
        e["WINEESYNC"] = "1"
        e["WINEMSYNC"] = "0"
    else:
        e["WINEESYNC"] = "0"
        e["WINEMSYNC"] = "0"
    if cfg.get("metal_hud"):
        e["MTL_HUD_ENABLED"] = "1"
    if cfg.get("avx"):
        e["ROSETTA_ADVERTISE_AVX"] = "1"
    # Diagnóstico sin Terminal: NeoEngine/debug_env.txt con líneas CLAVE=valor (p. ej. WINEDEBUG=+loaddll)
    try:
        for line in (NEO_ROOT / "debug_env.txt").read_text(encoding="utf-8").splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.strip().split("=", 1)
                if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k):
                    e[k] = v
    except OSError:
        pass
    # Variables propias de tu motor (p. ej. las que usa el launcher de GTA V para D3DMetal)
    for tok in shlex.split(str(cfg.get("extra_env") or "")):
        if "=" in tok:
            k, v = tok.split("=", 1)
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k):
                e[k] = os.path.expanduser(v)
    return e


def dxvk_in_system32(bottle: Path) -> bool:
    dll = bottle / "drive_c" / "windows" / "system32" / "d3d11.dll"
    try:
        with open(str(dll), "rb") as fh:
            data = fh.read(8 * 1024 * 1024)
        return b"dxvk" in data.lower()
    except OSError:
        return False


# =====================================================================================
#  Registro de Wine (user.reg)
# =====================================================================================
def _reg_section_bounds(lines: List[str], key_path: str) -> Tuple[Optional[int], int]:
    esc = key_path.replace("\\", "\\\\")
    sec_re = re.compile(r"^\[" + re.escape(esc) + r"\](\s|$)", re.I)
    start = None
    for i, line in enumerate(lines):
        if sec_re.match(line):
            start = i
            break
    if start is None:
        return None, len(lines)
    end = len(lines)
    for j in range(start + 1, len(lines)):
        if lines[j].startswith("["):
            end = j
            break
    return start, end


def get_reg_value(text: str, key_path: str, name: str) -> Optional[str]:
    lines = text.splitlines(keepends=True)
    start, end = _reg_section_bounds(lines, key_path)
    if start is None:
        return None
    rx = re.compile(r'^"' + re.escape(name) + r'"="(.*)"\s*$', re.I)
    for j in range(start + 1, end):
        m = rx.match(lines[j].rstrip("\n"))
        if m:
            return m.group(1)
    return None


def set_reg_value(text: str, key_path: str, name: str, value: str) -> str:
    """Pone "name"="value" (REG_SZ) en la sección key_path de un .reg de Wine."""
    lines = text.splitlines(keepends=True)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    new_line = '"%s"="%s"\n' % (name, value)
    start, end = _reg_section_bounds(lines, key_path)
    if start is None:
        esc = key_path.replace("\\", "\\\\")
        lines += ["\n", "[%s] %d\n" % (esc, int(time.time())), new_line]
        return "".join(lines)
    rx = re.compile(r'^"' + re.escape(name) + r'"=', re.I)
    for j in range(start + 1, end):
        if rx.match(lines[j]):
            lines[j] = new_line
            return "".join(lines)
    insert_at = end
    while insert_at - 1 > start and lines[insert_at - 1].strip() == "":
        insert_at -= 1
    lines.insert(insert_at, new_line)
    return "".join(lines)


def pgrep(pattern: str) -> List[int]:
    rc, out, _ = run(["pgrep", "-f", pattern], timeout=5)
    me = os.getpid()
    return [int(x) for x in out.split() if x.isdigit() and int(x) != me]


WINE_BINARIES = {"wine", "wine64", "wineserver", "winedbg", "wine-preloader", "wine64-preloader"}


def _is_engine_proc(text: str) -> bool:
    s = text.strip()
    if not s:
        return False
    if re.match(r"^[A-Za-z]:\\", s) or "/neoengine/engine/" in s.lower():
        return True
    first = os.path.basename(s.split(" ")[0])
    return first in WINE_BINARIES or first.lower().endswith(".exe")


def engine_process_pids(ps_args: str, ps_comm: str = "") -> List[int]:
    """Procesos de Wine (los .exe aparecen con su ruta de Windows), winedbg y el motor NeoEngine."""
    pids = set()
    me = os.getpid()
    for out in (ps_args, ps_comm):
        for line in out.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) < 2 or not parts[0].isdigit() or int(parts[0]) == me:
                continue
            if _is_engine_proc(parts[1]):
                pids.add(int(parts[0]))
    return sorted(pids)


def steam_is_stuck() -> bool:
    """Steam sigue en la lista de procesos pero su wineserver ya no está: quedó colgado."""
    return bool(pgrep(r"steam\.exe")) and not pgrep("wineserver")


def reset_engine(cfg: Dict[str, Any], quiet: bool = False) -> int:
    """Destraba todo: cierra Steam, Epic, juegos y lanzamientos colgados del motor."""
    killed = 0
    # Lanzamientos anteriores que quedaron esperando (no este).
    for pid in pgrep(r"cs2_launcher\.py.*--(play|launch|epic-play)"):
        try:
            os.kill(pid, 15)
            killed += 1
        except OSError:
            pass
    base = wine_base_cmd(cfg, "custom", NEO_BOTTLES / "cs2")
    ws = Path(base[0]).parent / "wineserver" if base else None
    for b in (NEO_BOTTLES.iterdir() if NEO_BOTTLES.is_dir() else []):
        if ws and ws.exists() and is_bottle(b):
            run([str(ws), "-k"], timeout=20, env=dict(os.environ, WINEPREFIX=str(b)))
    time.sleep(2)
    for pid in engine_process_pids(run(["ps", "-axww", "-o", "pid=,args="], timeout=10)[1],
                                   run(["ps", "-ax", "-o", "pid=,comm="], timeout=10)[1]):
        try:
            os.kill(pid, 9)
            killed += 1
        except OSError:
            pass
    if not quiet:
        ok("Motor destrabado (%d procesos cerrados)." % killed)
        notify("Motor destrabado: Steam, Epic y los juegos colgados se cerraron.")
    return killed


def apply_registry(cfg: Dict[str, Any], backend: str, bottle: Path, env: Dict[str, str]) -> None:
    key = r"Software\Wine\Mac Driver"
    values = {
        "RetinaMode": "y" if cfg.get("retina_mode") else "n",
        "CaptureDisplaysForFullscreen": "y" if cfg.get("capture_displays") else "n",
    }
    reg = bottle / "user.reg"
    if pgrep("wineserver"):
        # Hay un wineserver vivo: editar el archivo a mano se perdería. Usamos 'wine reg'.
        base = wine_base_cmd(cfg, backend, bottle)
        full_env = dict(os.environ, **env)
        for name, val in values.items():
            rc, _, err = run(base + ["reg", "add", "HKCU\\" + key, "/v", name, "/t", "REG_SZ",
                                     "/d", val, "/f"], timeout=60, env=full_env)
            (ok if rc == 0 else warn)("Registro (wine reg) %s=%s %s" % (name, val, "" if rc == 0 else err.strip()))
        return
    if not reg.exists():
        warn("No existe %s (¿la botella nunca se inició?)." % reg)
        return
    text = reg.read_text(encoding="latin-1")
    new = text
    for name, val in values.items():
        new = set_reg_value(new, key, name, val)
    note = write_with_backup(reg, new, encoding="latin-1")
    ok("Registro: RetinaMode=%s, CaptureDisplaysForFullscreen=%s (%s)" % (
        values["RetinaMode"], values["CaptureDisplaysForFullscreen"], note))


# =====================================================================================
#  Generadores: autoexec.cfg y cs2_video.txt
# =====================================================================================
def build_autoexec(cfg: Dict[str, Any]) -> str:
    sens = str(cfg.get("sensitivity") or "").strip()
    L = [
        "// ===== autoexec.cfg — generado por %s v%s (%s) =====" % (APP_NAME, VERSION, now_stamp()),
        "// Perfil competitivo para CS2 sobre D3DMetal (A18 Pro).",
        "// Se carga con '+exec autoexec' (el launcher lo agrega a las opciones de lanzamiento).",
        "",
        "// --- Frames ---",
        'fps_max "%d"' % int(cfg.get("fps_max", 120)),
        "// Menús con pocos FPS = menos calor y menos throttling térmico en la partida",
        'fps_max_ui "%d"' % int(cfg.get("fps_max_ui", 60)),
        "// Duerme después del tick del cliente cuando hay tope de FPS (menos input lag)",
        'engine_low_latency_sleep_after_client_tick "true"',
        "",
        "// --- Mouse ---",
        "// CS2 usa entrada cruda (raw input) SIEMPRE: m_rawinput y la aceleración interna ya no existen.",
        "// La aceleración que queda es la de macOS: Ajustes del Sistema > Ratón > Aceleración del puntero = NO.",
        'm_yaw "0.022"',
        'm_pitch "0.022"',
    ]
    if sens:
        L.append('sensitivity "%s"' % sens)
    L += [
        "",
        "// --- Red (CS2 es sub-tick: cl_interp / cl_updaterate / cl_cmdrate ya no aplican) ---",
        'rate "786432"',
        "// Sin buffer extra de paquetes = menor latencia (subí a 1 si tu Wi-Fi pierde paquetes)",
        'cl_net_buffer_ticks "0"',
        'mm_dedicated_search_maxping "%d"' % int(cfg.get("max_ping", 80)),
        "",
        "// --- Telemetría en pantalla (reemplazo de net_graph) ---",
        'cl_hud_telemetry_frametime_show "2"',
        'cl_hud_telemetry_ping_show "2"',
        'cl_hud_telemetry_net_misdelivery_show "2"',
        "",
        "host_writeconfig",
        'echo "[CS2 Launcher] autoexec cargado"',
        "",
    ]
    return "\n".join(L)


def parse_resolution(res: str) -> Tuple[int, int, str]:
    if res in RES_PRESETS:
        return RES_PRESETS[res]
    m = re.match(r"^\s*(\d{3,4})\s*[xX×]\s*(\d{3,4})\s*$", str(res))
    if not m:
        return RES_PRESETS["1280x800"]
    w, h = int(m.group(1)), int(m.group(2))
    ratio = w / float(h)
    aspect = "0" if abs(ratio - 4 / 3) < 0.05 else ("1" if abs(ratio - 16 / 9) < 0.05 else "2")
    return w, h, aspect


DISPLAY_MODES = ["sin bordes", "exclusiva", "ventana"]


def display_mode(cfg: Dict[str, Any]) -> str:
    m = cfg.get("display_mode")
    if m in DISPLAY_MODES:
        return m
    return "sin bordes" if cfg.get("fullscreen", True) else "ventana"


def build_video_settings(cfg: Dict[str, Any]) -> Dict[str, str]:
    res: Dict[str, str] = {}
    if str(cfg.get("resolution", "nativa")).lower() != "nativa":
        w, h, aspect = parse_resolution(cfg.get("resolution"))
        res = {"setting.defaultres": str(w), "setting.defaultresheight": str(h),
               "setting.aspectratiomode": aspect}
    # "nativa": se respeta la resolución del escritorio que eligió CS2 → sin cambio de modo de
    # pantalla (en Wine/macOS eso provoca parpadeos y alt-tab lentos); FSR baja el render interno.
    return dict(res, **{
        # Pantalla: "sin bordes" = pantalla completa en ventana. Con Wine/D3DMetal es lo estable: no hay
        # cambio de modo ni swapchain exclusiva (lo que deja la pantalla en negro al alternar o al cambiar
        # de Space). "exclusiva" = pantalla completa clásica; "ventana" = ventana normal.
        "setting.fullscreen": "1" if display_mode(cfg) == "exclusiva" else "0",
        "setting.nowindowborder": "1" if display_mode(cfg) == "sin bordes" else "0",
        "setting.fullscreen_min_on_focus_loss": "0",      # no minimizar si una notificación roba foco
        "setting.coop_fullscreen": "0",
        "setting.high_dpi": "1" if cfg.get("retina_mode") else "0",
        "setting.mat_vsync": "0",                         # V-Sync OFF
        "setting.r_low_latency": "0",                     # Reflex OFF (no existe en Metal)
        "setting.msaa_samples": "0",
        "setting.r_csgo_cmaa_enable": "0",
        "setting.videocfg_shadow_quality": "0",           # sombras globales: Bajo
        "setting.videocfg_dynamic_shadows": "1",          # sombras dinámicas: TODAS (ventaja)
        "setting.videocfg_texture_detail": "0",
        "setting.r_texturefilteringquality": "1",         # trilineal
        "setting.shaderquality": "0",
        "setting.videocfg_particle_detail": "0",
        "setting.videocfg_ao_detail": "0",
        "setting.videocfg_hdr_detail": "3",               # HDR: Rendimiento
        "setting.videocfg_fsr_detail": FSR_MAP.get(cfg.get("fsr", "quality"), "2"),
        "setting.r_player_visibility_mode": "1",          # Boost Player Contrast
        "AutoConfig": "2",                                # "configurado por el usuario"
    })


# Solo se usa si cs2_video.txt no existe. Si CS2 lo regenera por la versión, abrí el juego una
# vez y volvé a aplicar: el modo parche conserva Version/VendorID/DeviceID reales.
VIDEO_HEADER_FALLBACK = [("Version", "16")]


def patch_video_txt(existing: Optional[str], settings: Dict[str, str]) -> str:
    """Si el archivo existe, modifica solo nuestras claves (respeta Version/VendorID/DeviceID)."""
    if existing and "{" in existing and "}" in existing:
        nl = "\r\n" if "\r\n" in existing else "\n"
        text = existing
        for k, v in settings.items():
            rx = re.compile(r'^([ \t]*)"' + re.escape(k) + r'"([ \t]+)"[^"]*"', re.M | re.I)
            if rx.search(text):
                text = rx.sub(lambda m, k=k, v=v: '%s"%s"%s"%s"' % (m.group(1), k, m.group(2), v),
                              text, count=1)
            else:
                idx = text.rfind("}")
                before = text[:idx]
                if not before.endswith(("\n", "\r")):
                    before += nl
                text = before + '\t"%s"\t\t"%s"%s' % (k, v, nl) + text[idx:]
        return text
    lines = ['"video.cfg"', "{"]
    for k, v in VIDEO_HEADER_FALLBACK + list(settings.items()):
        lines.append('\t"%s"\t\t"%s"' % (k, v))
    lines += ["}", ""]
    return "\n".join(lines)


def write_game_configs(cfg: Dict[str, Any], ctx: Dict[str, Any]) -> None:
    title("Configs de CS2")
    cs2 = ctx.get("cs2_dir")
    if cs2:
        ae = cs2 / "game" / "csgo" / "cfg" / "autoexec.cfg"
        ok("autoexec.cfg → %s (%s)" % (ae, write_with_backup(ae, build_autoexec(cfg))))
    else:
        warn("No encontré la instalación de CS2 en las bibliotecas de Steam (¿instalado?).")
    steam_dir = ctx.get("steam_dir")
    dirs = userdata_cfg_dirs(steam_dir) if steam_dir else []
    if not dirs:
        warn("No hay userdata/<id>/730: abrí CS2 una vez (crea cs2_video.txt con la versión correcta) "
             "y volvé a aplicar.")
        return
    settings = build_video_settings(cfg)
    for acc, d in dirs:
        vt = d / "cs2_video.txt"
        if not vt.exists():
            # Sin archivo real no sabemos su "Version": CS2 lo crea al primer arranque y desde el
            # siguiente lanzamiento se parchea respetando su versión.
            warn("cs2_video.txt [cuenta %s] todavía no existe: CS2 lo crea en este primer arranque "
                 "y el launcher lo ajusta desde el próximo." % acc)
            continue
        existing = vt.read_text(encoding="utf-8", errors="replace")
        content = patch_video_txt(existing, settings)
        ok("cs2_video.txt [cuenta %s, parche] → %s" % (acc, write_with_backup(vt, content)))
    if str(cfg.get("resolution", "nativa")).lower() == "nativa":
        res_txt = "resolución nativa del escritorio"
    else:
        w, h, a = parse_resolution(cfg.get("resolution"))
        res_txt = "%dx%d (%s)" % (w, h, {"0": "4:3", "1": "16:9", "2": "16:10"}[a])
    info("Video: %s · FSR %s · Bajo + sombras dinámicas · V-Sync/Reflex OFF" % (res_txt, cfg.get("fsr")))


# =====================================================================================
#  Optimizaciones del sistema: overlay de Steam, Modo Juego, AWDL
# =====================================================================================
def vdf_set_text(text: str, path: List[str], key: str, value: str) -> str:
    """Pone path/key = value en un texto KeyValues (VDF) cambiando solo lo necesario.

    Crea los bloques que falten. Las claves se comparan sin mayúsculas, como hace Steam.
    """
    root: Dict[str, Any] = {"children": {}, "values": {}, "close": None, "depth": 0}
    stack = [root]
    pending: Optional[str] = None
    for m in _VDF_TOKEN.finditer(text):
        tok, brace, comment = m.groups()
        if comment is not None:
            continue
        node = stack[-1]
        if brace == "{":
            child: Dict[str, Any] = {"children": {}, "values": {}, "close": None, "depth": node["depth"] + 1}
            node["children"].setdefault((pending or "").lower(), child)
            stack.append(child)
            pending = None
        elif brace == "}":
            if len(stack) > 1:
                node["close"] = m.start()
                stack.pop()
            pending = None
        elif pending is None:
            pending = tok
        else:
            node["values"].setdefault(pending.lower(), (m.start(1), m.end(1)))
            pending = None

    esc = value.replace("\\", "\\\\").replace('"', '\\"')

    def insert_at_close(node: Dict[str, Any], block: str) -> str:
        close = node["close"] if node["close"] is not None else len(text)
        line_start = text.rfind("\n", 0, close) + 1
        if text[line_start:close].strip() == "":
            pos, pre = line_start, ""
        else:
            pos, pre = close, "\n"
        if pos == len(text) and text and not text.endswith("\n"):
            pre = "\n"
        return text[:pos] + pre + block + text[pos:]

    node = root
    for i, seg in enumerate(path):
        nxt = node["children"].get(seg.lower())
        if nxt is None:
            rest, d, lines = path[i:], node["depth"], []
            for j, name in enumerate(rest):
                lines += ['%s"%s"\n' % ("\t" * (d + j), name), "%s{\n" % ("\t" * (d + j))]
            lines.append('%s"%s"\t\t"%s"\n' % ("\t" * (d + len(rest)), key, esc))
            for j in reversed(range(len(rest))):
                lines.append("%s}\n" % ("\t" * (d + j)))
            return insert_at_close(node, "".join(lines))
        node = nxt
    if key.lower() in node["values"]:
        a, b = node["values"][key.lower()]
        return text[:a] + esc + text[b:]
    return insert_at_close(node, '%s"%s"\t\t"%s"\n' % ("\t" * node["depth"], key, esc))


OVERLAY_PATH = ["UserLocalConfigStore", "Software", "Valve", "Steam", "apps", CS2_APPID]


def steam_overlay_off(ctx: Dict[str, Any], appid: str = CS2_APPID) -> None:
    """Apaga el overlay de Steam solo para CS2 (Propiedades → General → overlay en el juego).

    El overlay inyecta gameoverlayrenderer64.dll y engancha cada Present: con D3DMetal suma tiempo
    de cuadro y es fuente típica de tirones. Steam reescribe localconfig.vdf al cerrarse, así que
    solo se edita con Steam cerrado.
    """
    if pgrep(r"steam\.exe"):
        warn("Steam está abierto: el overlay se apaga en el próximo lanzamiento con Steam cerrado.")
        return
    changed = 0
    for lc in sorted((ctx["steam_dir"] / "userdata").glob("*/config/localconfig.vdf")):
        raw = lc.read_bytes()
        text = raw.decode("utf-8", "surrogateescape")
        new = vdf_set_text(text, OVERLAY_PATH[:-1] + [str(appid)], "OverlayAppEnable", "0")
        if new == text:
            continue
        BACKUP_DIR.mkdir(parents=True, exist_ok=True)
        shutil.copy2(str(lc), str(BACKUP_DIR / ("localconfig.%s.%s.vdf.bak" % (lc.parent.parent.name, now_stamp()))))
        tmp = lc.with_name(lc.name + ".tmp")
        tmp.write_bytes(new.encode("utf-8", "surrogateescape"))
        os.replace(str(tmp), str(lc))
        changed += 1
    if changed:
        ok("Overlay de Steam desactivado para el juego %s (%d cuenta/s, backup en %s)" % (appid, changed, BACKUP_DIR))
    else:
        ok("Overlay de Steam ya estaba desactivado para el juego %s" % appid)


def set_game_mode(state: str) -> bool:
    """Modo Juego de macOS con gamepolicyctl (viene con Xcode). state: on | auto."""
    if not is_macos():
        return False
    rc, out, _ = run(["xcrun", "-f", "gamepolicyctl"], timeout=20)
    tool = out.strip()
    if rc != 0 or not tool:
        if state == "on":
            info("Modo Juego: no encontré gamepolicyctl (viene con Xcode); se omite.")
        return False
    rc, out, err = run([tool, "game-mode", "set", state], timeout=20)
    if rc == 0:
        if state == "on":
            ok("Modo Juego de macOS forzado (prioridad de CPU/GPU, Bluetooth de baja latencia)")
        else:
            info("Modo Juego vuelve a automático.")
        return True
    warn("No pude cambiar el Modo Juego: %s" % (err or out).strip()[:160])
    return False


def awdl_admin(state: str) -> int:
    if GUI_MODE:   # sin Terminal: la contraseña se pide con el diálogo nativo de macOS
        return run(["osascript", "-e", 'do shell script "/sbin/ifconfig awdl0 %s" with administrator privileges' % state],
                   timeout=120)[0]
    return subprocess.call(["sudo", "ifconfig", "awdl0", state])


def awdl_set(up: bool) -> bool:
    """Apaga/prende awdl0 (AirDrop, AirPlay, Continuidad). Sus saltos de canal causan picos de ping."""
    if not is_macos():
        return False
    rc, out, _ = run(["ifconfig", "awdl0"], timeout=5)
    if rc != 0:
        return False
    m = re.search(r"flags=\w+<([^>]*)>", out)
    is_up = bool(m and "UP" in m.group(1).split(","))
    if not up:
        if not is_up:
            return False
        info("Apagando awdl0 (AirDrop/Continuidad) mientras jugás. macOS te pide la contraseña.")
        if awdl_admin("down") == 0:
            ok("awdl0 apagado (se vuelve a prender al cerrar CS2)")
            return True
        warn("No se pudo apagar awdl0.")
        return False
    if awdl_admin("up") == 0:
        info("awdl0 restaurado (AirDrop/Continuidad de nuevo activos).")
    return True


# =====================================================================================
#  Contexto, comandos y lanzamiento
# =====================================================================================
def resolve_context(cfg: Dict[str, Any]) -> Dict[str, Any]:
    ctx: Dict[str, Any] = {"errors": []}
    if not cfg.get("bottle_path") and is_bottle(NEO_BOTTLES / "cs2"):
        cfg["bottle_path"] = str(NEO_BOTTLES / "cs2")   # botella por defecto de NeoEngine
    bottle = Path(cfg["bottle_path"]).expanduser() if cfg.get("bottle_path") else None
    if not bottle or not is_bottle(bottle):
        ctx["errors"].append("Botella inválida o no configurada: %r" % cfg.get("bottle_path"))
        return ctx
    ctx["bottle"] = bottle
    steam_dir = Path(cfg["steam_dir"]).expanduser() if cfg.get("steam_dir") else find_steam_dir(bottle)
    if not steam_dir or not (steam_dir / "steam.exe").exists():
        ctx["errors"].append("No encuentro steam.exe (configurá la carpeta de Steam).")
        return ctx
    ctx["steam_dir"] = steam_dir
    ctx["steam_exe"] = steam_dir / "steam.exe"
    backend = resolve_backend(cfg, bottle)
    ctx["backend"] = backend
    base = wine_base_cmd(cfg, backend, bottle)
    if not base or not Path(base[0]).exists():
        ctx["errors"].append("No encuentro el binario Wine para el backend '%s'." % backend)
        return ctx
    ctx["wine"] = base
    ctx["cs2_dir"] = find_cs2_dir(bottle, steam_dir)
    ctx["env"] = build_env(cfg, backend, bottle)
    return ctx


STEAM_MIN_FLAGS = ["-silent", "-cef-disable-gpu", "-cef-disable-gpu-compositing", "-no-dwrite"]
# El relanzamiento del actualizador de Steam (32 bits) se cae en NeoEngine: se arranca directo.
STEAM_NO_UPDATE_FLAGS = ["-noverifyfiles", "-nobootstrapupdate", "-skipinitialbootstrap",
                         "-norepairfiles", "-overridepackageurl"]


def game_flags(cfg: Dict[str, Any]) -> List[str]:
    # -novid: CS2 ya no tiene video de intro (inofensivo). -high: Wine pide prioridad alta,
    # pero en macOS sin root no puede bajar el 'nice' → efecto real mínimo. Se dejan igual.
    flags = ["-novid", "-nojoy", "-high", "+exec", "autoexec"]
    if cfg.get("renderer") == "vulkan":
        flags.append("-vulkan")   # Vulkan → winevulkan → MoltenVK (en vez de D3D11 → D3DMetal)
    extra = str(cfg.get("extra_game_args") or "").strip()
    if extra:
        flags += shlex.split(extra)
    return flags


def build_launch_cmd(cfg: Dict[str, Any], ctx: Dict[str, Any], appid: str = CS2_APPID) -> List[str]:
    cmd = list(ctx["wine"]) + [str(ctx["steam_exe"])] + STEAM_MIN_FLAGS
    if cfg.get("steam_no_update", True):
        cmd += STEAM_NO_UPDATE_FLAGS
    if str(appid) != CS2_APPID:
        return cmd + ["-applaunch", str(appid)] + list(cfg.get("_game_args") or [])
    if cfg.get("launch_mode") == "url":
        # steam://rungameid/730 NO transporta argumentos: hay que ponerlos en Propiedades del juego.
        return cmd + ["steam://rungameid/%s" % CS2_APPID]
    return cmd + ["-applaunch", CS2_APPID] + game_flags(cfg) + list(cfg.get("_game_args") or [])


def open_steam(cfg: Dict[str, Any]) -> None:
    """Abre Steam visible (sin -silent ni juego): para iniciar sesión e instalar/actualizar CS2."""
    ctx = resolve_context(cfg)
    if ctx["errors"]:
        for e in ctx["errors"]:
            bad(e)
        return
    cmd = list(ctx["wine"]) + [str(ctx["steam_exe"])] + [f for f in STEAM_MIN_FLAGS if f != "-silent"]
    if cfg.get("steam_no_update", True):
        cmd += STEAM_NO_UPDATE_FLAGS
    if not is_macos():
        print("  " + " ".join(shlex.quote(x) for x in cmd))
        return
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    WINE_LOG.parent.mkdir(parents=True, exist_ok=True)
    if not pgrep(r"steam\.exe"):
        record_steam_env(ctx["env"])
    with open(str(WINE_LOG), "w") as log:
        subprocess.Popen(cmd, env=dict(os.environ, **ctx["env"]), cwd=str(ctx["steam_dir"]),
                         stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    ok("Steam abierto en modo visible (log: %s). Iniciá sesión e instalá CS2." % WINE_LOG)


def print_plan(cfg: Dict[str, Any], ctx: Dict[str, Any]) -> None:
    title("Plan de lanzamiento (dry-run)")
    info("Backend: %s · Botella: %s (%s)" % (ctx["backend"], ctx["bottle"], bottle_kind(ctx["bottle"])))
    info("Steam: %s" % ctx["steam_dir"])
    info("CS2:   %s" % (ctx.get("cs2_dir") or "no encontrado"))
    print(_c("\n  Variables de entorno forzadas:", "1"))
    for k, v in ctx["env"].items():
        print("    %s=%s" % (k, v))
    print(_c("\n  Comando:", "1"))
    print("    " + " ".join(shlex.quote(x) for x in build_launch_cmd(cfg, ctx)))
    if cfg.get("launch_mode") == "url":
        warn("Modo URL: pegá esto en Steam > CS2 > Propiedades > Opciones de lanzamiento:")
        print("    " + " ".join(game_flags(cfg)))


def check_graphics_stack(cfg: Dict[str, Any], ctx: Dict[str, Any]) -> None:
    title("Pila gráfica")
    backend, bottle = ctx["backend"], ctx["bottle"]
    loc = d3dmetal_location(cfg, backend)
    if loc and loc.exists():
        ok("D3DMetal presente: %s" % loc)
    else:
        warn("No encontré D3DMetal.framework en %s (¿Wine sin GPTK?). Sin él no hay DX11→Metal." % loc)
    if dxvk_in_system32(bottle):
        warn("Hay un d3d11.dll de DXVK en system32; el launcher fuerza 'builtin' (D3DMetal) igual.")
    else:
        ok("Sin DXVK nativo en system32.")
    reg = bottle / "user.reg"
    if reg.exists():
        val = get_reg_value(reg.read_text(encoding="latin-1"), r"Software\Wine\Mac Driver", "RetinaMode")
        (ok if (val or "n").lower().startswith("n") else warn)("RetinaMode actual: %s" % (val or "(no definido = n)"))
    if backend == "crossover" and bottle.parent.resolve() != CX_BOTTLES.resolve():
        link = CX_BOTTLES / bottle.name
        if not link.exists():
            warn("CrossOver: la botella está fuera de su carpeta. Se usa CX_BOTTLE_PATH; si falla, creá un enlace:")
            info("    ln -s %s %s" % (shlex.quote(str(bottle)), shlex.quote(str(link))))


def power_and_memory_report() -> None:
    title("Energía y memoria unificada")
    rc, out, _ = run(["pmset", "-g"], timeout=10)
    if rc != 0:
        warn("No pude leer pmset (estado de energía desconocido).")
    elif re.search(r"lowpowermode\s+1", out):
        warn("Modo de bajo consumo ACTIVO: limita CPU/GPU. Desactivalo para jugar.")
        notify("Modo de bajo consumo activo: limita CPU y GPU.", "Desactivalo para jugar")
    else:
        ok("Modo de bajo consumo desactivado.")
    rc, out, _ = run(["pmset", "-g", "batt"], timeout=10)
    if "Battery Power" in out:
        warn("Estás a batería: conectá el cargador para frecuencias sostenidas.")
        notify("Estás a batería: conectá el cargador para mejor rendimiento.")
    rc, out, _ = run(["vm_stat"], timeout=10)
    m = re.search(r"page size of (\d+)", out)
    if m:
        ps = int(m.group(1))

        def pages(label: str) -> int:
            mm = re.search(r"%s:\s+(\d+)" % re.escape(label), out)
            return int(mm.group(1)) if mm else 0
        avail = (pages("Pages free") + pages("Pages inactive") + pages("Pages speculative")) * ps / 2**30
        (ok if avail > 3 else warn)("Memoria disponible aprox.: %.1f GB" % avail)
    rc, out, _ = run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], timeout=5)
    if out.strip().isdigit():
        lvl = int(out.strip())
        (ok if lvl < 2 else warn)("Presión de memoria: %s" % PRESSURE_NAMES.get(lvl, out.strip()))
    rc, out, _ = run(["sysctl", "-n", "vm.swapusage"], timeout=5)
    sw = parse_swap_used_mb(out)
    if sw is not None:
        (ok if sw < 1024 else warn)("Swap en uso: %.0f MB%s" % (sw, "" if sw < 1024 else
                                    " (macOS ya está usando el disco como memoria: cerrá apps)"))
    rc, out, _ = run(["ps", "-axm", "-o", "rss=,comm="], timeout=10)
    top = []
    for line in out.strip().splitlines()[:6]:
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0].isdigit():
            top.append("%s %.1f GB" % (os.path.basename(parts[1])[:28], int(parts[0]) / 2**20))
    if top:
        info("Más memoria ahora: " + " · ".join(top))


# Procesos que dibujan interfaces (no los de audio/voz): con prioridad baja ceden los 2 núcleos P a CS2.
# "bg" = QoS de fondo (núcleos E); "nice" = prioridad 10 (solo pesa cuando hay competencia por CPU).
DEPRIORITIZE_PATTERNS = [
    (r"steamwebhelper", "bg"),
    (r"Discord Helper \(Renderer\)", "nice"),
    (r"Discord Helper \(GPU\)", "nice"),
    (r"Google Chrome Helper \(Renderer\)", "nice"),
    (r"Google Chrome Helper \(GPU\)", "nice"),
    (r"Spotify Helper \(Renderer\)", "nice"),
    (r"Spotify Helper \(GPU\)", "nice"),
    (r"com\.apple\.WebKit\.WebContent", "nice"),
]


def deprioritize_background(done: set) -> int:
    """Baja la prioridad de las UIs de Steam/Discord/Chrome/Spotify. Nunca toca el proceso de voz."""
    n = 0
    for pattern, mode in DEPRIORITIZE_PATTERNS:
        for pid in pgrep(pattern):
            if pid in done:
                continue
            if mode == "bg":
                rc, _, _ = run(["taskpolicy", "-b", "-p", str(pid)], timeout=5)
                if rc != 0:
                    run(["renice", "-n", "15", "-p", str(pid)], timeout=5)
            else:
                run(["renice", "-n", "10", "-p", str(pid)], timeout=5)
            done.add(pid)
            n += 1
    return n


# ---------- memoria por app y "modo partida" ----------
HEAVY_APP_MIN_MB = 300
NEVER_CLOSE = {"Terminal", "Finder", "Claude", "iTerm", "iTerm2", "Steam", "Activity Monitor",
               "Monitor de Actividad", "Dock", "Neo Launcher", "NeoLauncher"}
# Apps livianas en memoria pero que queman CPU mientras están abiertas.
CPU_HOG_APPS = {"System Settings": "su panel Almacenamiento calcula tamaños y usa mucha CPU"}


def app_of_process(args: str) -> str:
    """Nombre legible de un proceso: la app .app que lo contiene, el .exe de Wine o el binario."""
    m = re.search(r"/([^/]+)\.app/", args)
    if m:
        return m.group(1)
    m = re.search(r"([^\\/:\s\"]+\.exe)", args, re.I)
    if m:
        return m.group(1)
    first = args.strip().split(" ")[0] if args.strip() else "?"
    return os.path.basename(first) or first


def parse_ps_apps(out: str) -> List[Tuple[str, float]]:
    """Suma la memoria (MB) de todos los procesos de cada app (.app). Ordenado de mayor a menor."""
    agg: Dict[str, float] = {}
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or not parts[0].isdigit():
            continue
        m = re.search(r"/([^/]+)\.app/", parts[1])
        if m:
            agg[m.group(1)] = agg.get(m.group(1), 0.0) + int(parts[0]) / 1024.0
    return sorted(agg.items(), key=lambda kv: -kv[1])


def offer_close_heavy_apps() -> None:
    rc, out, _ = run(["ps", "-axo", "rss=,args="], timeout=10)
    apps = [(n, mb) for n, mb in parse_ps_apps(out)
            if (mb >= HEAVY_APP_MIN_MB or n in CPU_HOG_APPS) and n not in NEVER_CLOSE]
    if not apps:
        ok("No hay apps pesadas abiertas.")
        return
    info("Con 8 GB compartidos entre CPU y GPU, cada GB libre evita que macOS mande el juego al swap.")
    if GUI_MODE:
        # Desde la app no se pregunta nada: un diálogo puede quedar escondido detrás de otra ventana
        # y frenar el lanzamiento. Solo se avisa qué conviene cerrar.
        names = [n for n, _mb in apps][:3]
        notify("Para más memoria, cerrá: %s" % ", ".join(names))
        return
    for name, mb in apps:
        hint = " (si la usás para voz, mejor dejala y seguí los consejos de Discord)" if name == "Discord" else ""
        what = CPU_HOG_APPS.get(name, "Usa %.1f GB" % (mb / 1024))
        if confirm("¿Cerrar %s? %s%s" % (name, what[0].upper() + what[1:], hint), False):
            safe = name.replace('"', "")
            rc, _, err = run(["osascript", "-e", 'tell application "%s" to quit' % safe], timeout=30)
            if rc == 0:
                ok("%s cerrada (libera ~%.1f GB)" % (name, mb / 1024))
            else:
                warn("No pude cerrar %s: %s" % (name, err.strip()[:100]))


# ---------- monitor de sesión ----------
PRESSURE_NAMES = {1: "normal", 2: "advertencia", 4: "crítica"}


def parse_swap_used_mb(text: str) -> Optional[float]:
    m = re.search(r"used\s*=\s*([\d.]+)([MG])", text)
    if not m:
        return None
    v = float(m.group(1))
    return v * 1024 if m.group(2) == "G" else v


def parse_top_cpu(out: str, n: int = 6) -> List[Tuple[str, float, float]]:
    """Líneas 'pcpu rss args' (ps -r) → [(nombre, %cpu, MB)] agrupado por nombre."""
    agg: Dict[str, List[float]] = {}
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) != 3:
            continue
        try:
            cpu, rss = float(parts[0].replace(",", ".")), int(parts[1]) / 1024.0
        except ValueError:
            continue
        name = app_of_process(parts[2])
        a = agg.setdefault(name, [0.0, 0.0])
        a[0] += cpu
        a[1] += rss
    top = sorted(agg.items(), key=lambda kv: -kv[1][0])[:n]
    return [(k, v[0], v[1]) for k, v in top]


class SessionMonitor(threading.Thread):
    """Mide la partida cada N s: presión de memoria, swap, procesos que más CPU usan y avisos térmicos."""

    def __init__(self, path: Path, interval: float = 5.0):
        super().__init__(daemon=True, name="cs2-monitor")
        self.path = path
        self.interval = interval
        self._stop_evt = threading.Event()
        self.samples: List[Dict[str, Any]] = []

    def sample(self) -> Dict[str, Any]:
        s: Dict[str, Any] = {"t": time.time()}
        rc, out, _ = run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], timeout=5)
        s["pressure"] = int(out.strip()) if out.strip().isdigit() else None
        rc, out, _ = run(["sysctl", "-n", "vm.swapusage"], timeout=5)
        s["swap_mb"] = parse_swap_used_mb(out)
        rc, out, _ = run(["ps", "-axro", "pcpu=,rss=,args="], timeout=10)
        s["top"] = parse_top_cpu(out)
        rc, out, _ = run(["pmset", "-g", "therm"], timeout=5)
        s["therm"] = [ln.strip() for ln in out.splitlines() if ln.strip() and not ln.startswith("Note:")]
        return s

    def run(self) -> None:
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            fh = open(str(self.path), "w", encoding="utf-8")
        except OSError:
            return
        with fh:
            fh.write("# %s · sesión CS2 · %s\n" % (APP_NAME, now_stamp()))
            while not self._stop_evt.wait(self.interval):
                s = self.sample()
                self.samples.append(s)
                fh.write("%s presion=%s swap=%sMB top=%s therm=%s\n" % (
                    time.strftime("%H:%M:%S", time.localtime(s["t"])), s["pressure"],
                    "?" if s["swap_mb"] is None else "%.0f" % s["swap_mb"],
                    "; ".join("%s %.0f%% %.0fMB" % t for t in s["top"]), " | ".join(s["therm"])))
                fh.flush()

    def stop(self) -> None:
        self._stop_evt.set()


FRIENDLY_HOGS = {
    "StorageManagementService": "panel Almacenamiento de Configuración del Sistema: cerralo",
    "ApplicationsStorageExtension": "panel Almacenamiento de Configuración del Sistema: cerralo",
    "Storage": "panel Almacenamiento de Configuración del Sistema: cerralo",
    "corespotlightd": "Spotlight indexando: agregá NeoEngine a Privacidad de Spotlight",
    "mdworker_shared": "Spotlight indexando: agregá NeoEngine a Privacidad de Spotlight",
    "mds_stores": "Spotlight indexando: agregá NeoEngine a Privacidad de Spotlight",
    "Neo Launcher": "el launcher abierto durante la partida",
}


def summarize_session(samples: List[Dict[str, Any]]) -> List[Tuple[str, str]]:
    """Diagnóstico de la partida: [(nivel, mensaje)] con nivel ok/warn/bad/info."""
    res: List[Tuple[str, str]] = []
    if not samples:
        return [("info", "Partida muy corta: no hay muestras.")]
    mins = (samples[-1]["t"] - samples[0]["t"]) / 60.0
    res.append(("info", "Muestras: %d en %.0f min" % (len(samples), mins)))
    pres = [s["pressure"] for s in samples if s.get("pressure")]
    if pres:
        worst = max(pres)
        bad_pct = 100.0 * sum(1 for p in pres if p >= 2) / len(pres)
        lvl = "ok" if worst < 2 else ("warn" if worst == 2 else "bad")
        res.append((lvl, "Presión de memoria máxima: %s (%.0f%% del tiempo en advertencia o peor)" % (
            PRESSURE_NAMES.get(worst, str(worst)), bad_pct)))
    swaps = [s["swap_mb"] for s in samples if s.get("swap_mb") is not None]
    if swaps:
        grow = max(swaps) - swaps[0]
        lvl = "ok" if grow < 256 else ("warn" if grow < 1024 else "bad")
        res.append((lvl, "Swap: %.0f MB al empezar → máximo %.0f MB (+%.0f MB durante la partida)" % (
            swaps[0], max(swaps), grow)))
    acc: Dict[str, List[float]] = {}
    for s in samples:
        for name, cpu, mb in s.get("top", []):
            a = acc.setdefault(name, [0.0, 0.0])
            a[0] += cpu
            a[1] = max(a[1], mb)
    others = [(n, v[0] / len(samples), v[1]) for n, v in acc.items()
              if not re.search(r"cs2\.exe|wine|steam", n, re.I)]
    others.sort(key=lambda x: -x[1])
    for name, cpu, mb in others[:3]:
        if cpu >= 5:
            hint = FRIENDLY_HOGS.get(name)
            res.append(("warn" if cpu >= 25 else "info",
                        "Compitió con el juego: %s%s · %.0f%% de CPU promedio · hasta %.0f MB" % (
                            name, " (%s)" % hint if hint else "", cpu, mb)))
    therm = sum(1 for s in samples if s.get("therm"))
    if therm:
        res.append(("warn", "Avisos térmicos de macOS en %d muestras: el chip bajó frecuencia por calor." % therm))
    return res


def session_log_path() -> Path:
    base = NEO_ROOT / "logs" if (NEO_ROOT / "logs").is_dir() else CONFIG_DIR
    return base / ("cs2_sesion_%s.log" % now_stamp())


def launch(cfg: Dict[str, Any], dry_run: bool = False, appid: str = CS2_APPID) -> None:
    appid = str(appid)
    is_cs2 = appid == CS2_APPID
    gkey = "steam:" + appid
    cfg = game_cfg(cfg, gkey)          # ajustes propios del juego (MetalFX, FPS, sync, opciones…)
    ctx = resolve_context(cfg)
    if ctx["errors"]:
        for e in ctx["errors"]:
            bad(e)
        gui_alert("No pude preparar el juego", "\n".join(ctx["errors"]))
        return
    game = next((g for g in scan_library(ctx) if g["appid"] == appid), None)
    if not is_cs2 and (not game or game["state"] != "installed"):
        bad("El juego %s no está instalado." % appid)
        gui_alert("Ese juego no está instalado", "Instalalo desde la Tienda del launcher.")
        return
    gname = "CS2" if is_cs2 else game["name"]
    if dry_run:
        print_plan(cfg, ctx)
        return
    if not is_macos():
        bad("El lanzamiento solo funciona en macOS. Usá --dry-run para ver el plan.")
        return

    notify("Preparando %s (Steam se abre minimizado)…" % gname)
    title("Pre-vuelo")
    power_and_memory_report()
    disk_space_report(ctx)
    if cfg.get("close_heavy_apps", True):
        title("Modo partida: memoria libre para %s" % gname)
        offer_close_heavy_apps()
    if pgrep(r"Discord\.app/Contents/MacOS/Discord"):
        info("Discord abierto: dejalo minimizado durante la partida (una ventana oculta no se redibuja).")

    # Un Steam/wineserver ya abierto conserva el backend y la sync con que arrancó:
    # si no se cierra, D3DMetal/MSync/RetinaMode podrían no aplicarse a CS2.
    if steam_is_stuck():
        warn("Steam quedó colgado (su motor se cerró, seguramente por falta de memoria): lo reinicio.")
        notify("Steam estaba colgado: lo reinicio y abro %s." % gname)
        reset_engine(cfg, quiet=True)
        time.sleep(1)
    same_env = steam_env_matches(ctx["env"]) if pgrep(r"steam\.exe") else None
    needs_restart = same_env is False or (same_env is None and bool(stored_game_settings(gkey)))
    if pgrep(r"steam\.exe") and GUI_MODE and needs_restart:
        busy = any_steam_game_running(ctx)
        if busy:
            warn("Steam tiene otros ajustes, pero %s está abierto: no lo cierro." % busy)
        else:
            info("Steam está abierto con otros ajustes: lo reinicio para aplicar los de %s." % gname)
            notify("Reinicio Steam para aplicar los ajustes de %s." % gname)
            if steam_restart_for(cfg, ctx):
                ok("Steam cerrado.")
            else:
                warn("Steam no se cerró; sigo con el que está abierto.")
    if pgrep(r"steam\.exe") and GUI_MODE:
        info("Steam ya está abierto: le paso el juego al Steam que está corriendo.")
    elif pgrep(r"steam\.exe"):
        warn("Steam ya está abierto en Wine: conserva el backend/sync con que arrancó.")
        if confirm("¿Cerrarlo y relanzar limpio (recomendado)?", True):
            run(list(ctx["wine"]) + [str(ctx["steam_exe"]), "-shutdown"], timeout=60,
                env=dict(os.environ, **ctx["env"]))
            for _ in range(30):
                if not pgrep(r"steam\.exe") and not pgrep("wineserver"):
                    break
                time.sleep(1)
            if pgrep(r"steam\.exe"):
                warn("Steam sigue abierto; continúo igual.")
            else:
                ok("Steam cerrado.")

    title("Botella")
    apply_registry(cfg, ctx["backend"], ctx["bottle"], ctx["env"])
    if is_cs2 and cfg.get("apply_cfg_on_launch"):
        write_game_configs(cfg, ctx)
    if cfg.get("steam_overlay_off", True):
        steam_overlay_off(ctx, appid)

    title("Lanzando")
    # Evita que la pantalla o el sistema se duerman en colas largas de matchmaking sin input.
    caf = None
    try:
        caf = subprocess.Popen(["caffeinate", "-dis", "-w", str(os.getpid())])
        ok("caffeinate -dis activo (pid %d)" % caf.pid)
    except OSError as e:
        warn("caffeinate no disponible: %s" % e)
    game_mode = cfg.get("force_game_mode", True) and set_game_mode("on")
    awdl = cfg.get("disable_awdl") and awdl_set(False)

    steam_was_open = bool(pgrep(r"steam\.exe"))
    if steam_was_open:
        warn("Steam sigue abierto: recibe -applaunch, pero sus flags mínimos no se aplican.")
    else:
        record_steam_env(ctx["env"])
    env = dict(os.environ, **ctx["env"])
    cmd = build_launch_cmd(cfg, ctx, appid)
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    WINE_LOG.parent.mkdir(parents=True, exist_ok=True)
    log = open(str(WINE_LOG), "w")
    console = Path(ctx["steam_dir"]) / "logs" / "console_log.txt"
    t_sent = time.time()
    proc = subprocess.Popen(cmd, env=env, cwd=str(ctx["steam_dir"]), stdout=log,
                            stderr=subprocess.STDOUT, start_new_session=True)
    retried = False
    info("Steam (modo mínimo) iniciado. Log: %s" % WINE_LOG)
    if cfg.get("metal_hud"):
        info("Metal HUD activo (MTL_HUD_ENABLED=1): FPS y frametimes arriba a la derecha.")

    def running() -> bool:
        return bool(pgrep(r"cs2\.exe")) if is_cs2 else game_process_running(game["installdir"])

    helped: set = set()
    t0 = time.time()
    in_game = False
    crashed = False
    interrupted = False
    t_game = 0.0
    played = 0.0
    needles = [("\\common\\%s\\" % game["installdir"]), ("/common/%s/" % game["installdir"])] if game else []
    if is_cs2:
        needles.append("cs2.exe")
    dbg_before = set(crash_dialog_pids())
    monitor: Optional[SessionMonitor] = None
    try:
        info("Esperando %s (la primera vez Steam puede actualizarse)… Ctrl+C para cancelar." % gname)
        while time.time() - t0 < 900:
            if cfg.get("deprioritize_webhelper"):
                deprioritize_background(helped)
            if running():
                in_game = True
                break
            # Un Steam sano anota el pedido (-applaunch) en su console_log enseguida. Si en 30 s no
            # anotó nada, está colgado: se cierra todo y se abre un Steam nuevo con el juego.
            if steam_was_open and not retried and time.time() - t_sent > 30:
                try:
                    answered = console.stat().st_mtime >= t_sent - 1
                except OSError:
                    answered = True
                if not answered:
                    retried = True
                    warn("Steam no responde: lo reinicio y vuelvo a abrir %s." % gname)
                    notify("Steam no respondía: lo reinicio y abro %s." % gname)
                    reset_engine(cfg, quiet=True)
                    time.sleep(2)
                    t_sent = time.time()
                    record_steam_env(ctx["env"])
                    proc = subprocess.Popen(cmd, env=env, cwd=str(ctx["steam_dir"]), stdout=log,
                                            stderr=subprocess.STDOUT, start_new_session=True)
                    continue
            if proc.poll() is not None and not pgrep(r"steam\.exe"):
                bad("Steam se cerró antes de abrir %s (código %s). Últimas líneas del log:" % (gname, proc.returncode))
                gui_alert("Steam se cerró antes de abrir %s" % gname, "Revisá %s" % WINE_LOG)
                log.flush()
                tail = WINE_LOG.read_text(errors="replace").splitlines()[-15:]
                for line in tail:
                    print("    " + line)
                break
            time.sleep(2)
        if in_game:
            t_game = time.time()
            ok("%s en ejecución (%.0f s). ¡GL HF! Este terminal queda vigilando." % (gname, time.time() - t0))
            if cfg.get("session_monitor", True):
                monitor = SessionMonitor(session_log_path())
                monitor.start()
                info("Monitor de sesión activo → %s" % monitor.path)
            while running():
                if cfg.get("deprioritize_webhelper"):
                    deprioritize_background(helped)
                new_dbg = set(crash_dialog_pids()) - dbg_before
                if new_dbg:
                    # Algo se cayó y quedó esperando a winedbg. Si es el juego (congelado), se cierra
                    # para no trabar la Mac; si el juego sigue vivo, era otro programa (p. ej. Steam).
                    if game_hung(needles):
                        crashed = True
                        bad("%s se cayó (error dentro del motor): lo cierro." % gname)
                        kill_crashed(needles)
                        break
                    dbg_before |= new_dbg
                time.sleep(5)
            played = time.time() - t_game
            ok("%s cerrado." % gname)
        elif time.time() - t0 >= 900:
            warn("%s no apareció en 15 minutos." % gname)
            gui_alert("%s no apareció en 15 minutos" % gname, "Puede que Steam esté actualizando. Revisá %s" % WINE_LOG)
    except KeyboardInterrupt:
        print()
        interrupted = True
        warn("Interrumpido por el usuario.")
    finally:
        if in_game and not played:
            played = time.time() - t_game
        if monitor:
            monitor.stop()
            monitor.join(3)
            title("Diagnóstico de la partida")
            summary = summarize_session(monitor.samples)
            for lvl, msg in summary:
                {"ok": ok, "warn": warn, "bad": bad}.get(lvl, info)(msg)
            info("Detalle: %s" % monitor.path)
            try:
                monitor.path.with_suffix(".json").write_text(json.dumps({
                    "when": time.strftime("%d/%m %H:%M"), "appid": appid, "game": gname,
                    "items": [{"level": lvl, "message": msg} for lvl, msg in summary]}, ensure_ascii=False))
            except OSError:
                pass
            problems = [m for lvl, m in summary if lvl in ("bad", "warn")]
            notify(problems[0] if problems else "Partida sin problemas de memoria, CPU ni calor.",
                   "Diagnóstico de la partida" + (" (+%d más)" % (len(problems) - 1) if len(problems) > 1 else ""))
        if caf and caf.poll() is None:
            caf.terminate()
            info("caffeinate detenido.")
        if game_mode:
            set_game_mode("auto")
        if awdl:
            awdl_set(True)
        log.close()
        if cfg.get("kill_steam_on_exit") and pgrep(r"steam\.exe"):
            run(list(ctx["wine"]) + [str(ctx["steam_exe"]), "-shutdown"], timeout=60, env=env)
            info("Steam cerrado (-shutdown).")
        if not interrupted:
            finish_session(cfg, gkey, gname, in_game, played, crashed)


# =====================================================================================
#  Menús interactivos
# =====================================================================================
SETTINGS_SPEC: List[Tuple[str, str, Any]] = [
    ("backend", "Backend Wine", ["auto", "crossover", "whisky", "custom"]),
    ("wine_bin", "Binario wine (backend custom / motor propio)", str),
    ("sync_mode", "Sincronización", ["msync", "esync", "none"]),
    ("metal_hud", "Metal HUD (MTL_HUD_ENABLED)", bool),
    ("retina_mode", "Retina / High-DPI", bool),
    ("capture_displays", "CaptureDisplaysForFullscreen", bool),
    ("avx", "Anunciar AVX vía Rosetta", bool),
    ("fps_max", "fps_max (en partida)", int),
    ("fps_max_ui", "fps_max_ui (menús)", int),
    ("max_ping", "Ping máximo de matchmaking", int),
    ("sensitivity", "Sensibilidad (vacío = no tocar)", str),
    ("resolution", "Resolución (nativa | 1280x800 | 1280x960 | AnchoxAlto)", "res"),
    ("renderer", "Renderizador", ["d3d11", "vulkan"]),
    ("steam_overlay_off", "Apagar overlay de Steam en CS2", bool),
    ("force_game_mode", "Forzar Modo Juego de macOS", bool),
    ("disable_awdl", "Apagar AirDrop/awdl0 al jugar (Wi-Fi)", bool),
    ("fsr", "AMD FSR 1.0", ["off", "ultra", "quality", "balanced", "performance"]),
    ("display_mode", "Modo de pantalla de CS2 (sin bordes = estable en Mac)", DISPLAY_MODES),
    ("deprioritize_webhelper", "Bajar prioridad de UIs (Steam/Discord/Chrome)", bool),
    ("close_heavy_apps", "Ofrecer cerrar apps pesadas antes de jugar", bool),
    ("session_monitor", "Monitor de sesión (memoria/CPU/calor)", bool),
    ("reopen_launcher", "Volver al launcher al cerrar el juego", bool),
    ("apply_cfg_on_launch", "Regenerar configs en cada lanzamiento", bool),
    ("kill_steam_on_exit", "Cerrar Steam al salir de CS2", bool),
    ("launch_mode", "Modo de lanzamiento", ["applaunch", "url"]),
    ("steam_no_update", "Steam sin auto-actualización", bool),
    ("extra_game_args", "Argumentos extra para CS2", str),
    ("extra_env", "Variables extra del motor (CLAVE=valor …)", str),
]


def fmt_val(v: Any) -> str:
    if isinstance(v, bool):
        return _c("ON", "32") if v else _c("off", "90")
    return str(v) if v != "" else _c("(vacío)", "90")


def menu_settings(cfg: Dict[str, Any]) -> None:
    while True:
        title("Ajustes")
        for i, (k, label, _t) in enumerate(SETTINGS_SPEC, 1):
            print("  %2d) %-46s %s" % (i, label, fmt_val(cfg.get(k))))
        print("   0) Volver")
        sel = ask("Número a cambiar")
        if sel in ("", "0"):
            save_config(cfg)
            return
        if not sel.isdigit() or not 1 <= int(sel) <= len(SETTINGS_SPEC):
            continue
        k, label, t = SETTINGS_SPEC[int(sel) - 1]
        if t is bool:
            cfg[k] = not cfg.get(k)
        elif isinstance(t, list):
            v = ask("%s %s" % (label, "/".join(t)), str(cfg.get(k)))
            if v in t:
                cfg[k] = v
            else:
                warn("Valor inválido.")
        elif t is int:
            v = ask(label, str(cfg.get(k)))
            if v.lstrip("-").isdigit():
                cfg[k] = int(v)
        elif t == "res":
            v = ask(label, str(cfg.get(k)))
            if v.lower() == "nativa" or v in RES_PRESETS or re.match(r"^\d{3,4}[xX×]\d{3,4}$", v):
                cfg[k] = v
            else:
                warn("Formato: 1280x800")
        else:
            v = ask(label + " ('-' = borrar)", str(cfg.get(k) or "")).strip()
            cfg[k] = "" if v == "-" else v
        save_config(cfg)


def pick(items: List[str], prompt: str) -> Optional[int]:
    for i, it in enumerate(items, 1):
        print("  %2d) %s" % (i, it))
    sel = ask(prompt)
    if sel.isdigit() and 1 <= int(sel) <= len(items):
        return int(sel) - 1
    return None


def menu_paths(cfg: Dict[str, Any]) -> None:
    title("Botella y Steam")
    cands = known_bottles()
    idx = None
    if cands:
        labels = ["%s  [%s]" % (b, bottle_kind(b)) for b in cands]
        idx = pick(labels, "Elegí la botella (Enter = escribir ruta)")
    else:
        warn("No encontré botellas de CrossOver/Whisky en sus carpetas habituales.")
    if idx is not None:
        cfg["bottle_path"] = str(cands[idx])
    else:
        p = ask("Ruta de la botella (carpeta que contiene drive_c)", cfg.get("bottle_path", ""))
        cfg["bottle_path"] = os.path.expanduser(p)
    if not cfg.get("bottle_path") or not is_bottle(Path(cfg["bottle_path"])):
        bad("Eso no parece una botella de Wine (falta drive_c / user.reg).")
        save_config(cfg)
        return
    bottle = Path(cfg["bottle_path"])
    sd = find_steam_dir(bottle)
    if sd:
        ok("Steam encontrado: %s" % sd)
        if confirm("¿Usar esta carpeta de Steam?", True):
            cfg["steam_dir"] = str(sd)
    if not cfg.get("steam_dir") or not (Path(cfg["steam_dir"]) / "steam.exe").exists():
        cfg["steam_dir"] = os.path.expanduser(ask("Carpeta de Steam (contiene steam.exe)", cfg.get("steam_dir", "")))
    save_config(cfg)
    ctx = resolve_context(cfg)
    if not ctx["errors"]:
        ok("Backend resuelto: %s" % ctx["backend"])
        ok("CS2: %s" % (ctx.get("cs2_dir") or "no encontrado en las bibliotecas"))
    else:
        for e in ctx["errors"]:
            bad(e)


def disk_space_report(ctx: Dict[str, Any]) -> None:
    target = ctx.get("cs2_dir") or ctx.get("bottle")
    if not target:
        return
    try:
        free = shutil.disk_usage(str(target)).free / 1e9
    except OSError:
        return
    if free < 15:
        warn("Solo %.1f GB libres en el disco: las actualizaciones de CS2, la caché de shaders y el swap "
             "de macOS (con 8 GB de memoria se usa bastante) necesitan margen." % free)
    else:
        ok("Espacio libre en el disco: %.1f GB" % free)


def run_diagnostics(cfg: Dict[str, Any], interactive: bool = True) -> None:
    power_and_memory_report()
    ctx = resolve_context(cfg)
    if ctx["errors"]:
        for e in ctx["errors"]:
            bad(e)
        info("Configurá la botella con la opción 1 para diagnosticar la pila gráfica.")
        return
    disk_space_report(ctx)
    check_graphics_stack(cfg, ctx)
    if interactive and confirm("¿Aplicar ahora RetinaMode=%s en el registro?" % (
            "y" if cfg["retina_mode"] else "n"), True):
        apply_registry(cfg, ctx["backend"], ctx["bottle"], ctx["env"])


def header(cfg: Dict[str, Any]) -> None:
    bar = "═" * 62
    print(_c("\n" + bar, "35;1"))
    print(_c("  %s v%s · Counter-Strike 2 · D3DMetal" % (APP_NAME, VERSION), "35;1"))
    print(_c(bar, "35;1"))
    print("  Botella: %s" % (cfg.get("bottle_path") or "—"))
    print("  Sync: %s · Retina: %s · HUD: %s · fps_max %s · %s · FSR %s" % (
        cfg["sync_mode"], "y" if cfg["retina_mode"] else "n", "on" if cfg["metal_hud"] else "off",
        cfg["fps_max"], cfg["resolution"], cfg["fsr"]))


def main_menu(cfg: Dict[str, Any]) -> None:
    while True:
        header(cfg)
        print("""
   1) Seleccionar botella / Steam
   2) Diagnóstico (D3DMetal, DXVK, RetinaMode, energía, memoria, espacio)
   3) Generar autoexec.cfg + cs2_video.txt
   4) Activar/desactivar Metal HUD
   5) Ajustes
   6) Ver plan de lanzamiento (dry-run)
   7) 🚀 LANZAR CS2
   0) Salir""")
        sel = ask("Opción")
        if sel == "0":
            save_config(cfg)
            return
        if sel == "1":
            menu_paths(cfg)
        elif sel == "2":
            title("Diagnóstico")
            run_diagnostics(cfg)
        elif sel == "4":
            cfg["metal_hud"] = not cfg["metal_hud"]
            save_config(cfg)
            ok("Metal HUD: %s" % ("ON" if cfg["metal_hud"] else "off"))
        elif sel == "5":
            menu_settings(cfg)
        elif sel == "7":
            launch(cfg)
        elif sel in ("3", "6"):
            ctx = resolve_context(cfg)
            if ctx["errors"]:
                for e in ctx["errors"]:
                    bad(e)
                info("Usá la opción 1 primero.")
            elif sel == "3":
                write_game_configs(cfg, ctx)
            else:
                print_plan(cfg, ctx)


# =====================================================================================
#  API para la interfaz (Neo Launcher.app): todo responde en JSON
# =====================================================================================
def _sysctl_int(name: str) -> Optional[int]:
    out = run(["sysctl", "-n", name], timeout=5)[1].strip()
    return int(out) if out.isdigit() else None


# =====================================================================================
#  Compatibilidad: qué juegos pueden andar con el motor
# =====================================================================================
# Lista pública de juegos con anti-cheat (AreWeAntiCheatYet). En Mac no existen los módulos de
# EAC/BattlEye para Wine, así que cualquier anti-cheat de cliente bloquea el juego.
AWACY_URL = "https://raw.githubusercontent.com/AreWeAntiCheatYet/AreWeAntiCheatYet/master/games.json"
COMPAT_CACHE = CONFIG_DIR / "compatibilidad.json"
OK_ANTICHEATS = {"vac", "valve anti-cheat", "fairfight", "punkbuster"}      # del lado del servidor
KNOWN_BROKEN_STEAM = {"331160": "Se cierra al iniciar con tu motor (probado en tu Mac)"}   # Cars
ALWAYS_OK_STEAM = {"730"}                                                                  # CS2


def norm_title(s: str) -> str:
    return re.sub(r"[^a-z0-9]+", " ", str(s).lower()).strip()


def parse_awacy(data: Any) -> Dict[str, Dict[str, str]]:
    steam: Dict[str, str] = {}
    epic: Dict[str, str] = {}
    names: Dict[str, str] = {}
    for g in data if isinstance(data, list) else []:
        if not isinstance(g, dict):
            continue
        acs = [str(a) for a in (g.get("anticheats") or []) if a]
        blocking = [a for a in acs if a.strip().lower() not in OK_ANTICHEATS]
        status = str(g.get("status") or "")
        if not blocking and status not in ("Denied", "Broken"):
            continue
        reason = ("Anti-cheat %s: no funciona con Wine en Mac" % ", ".join(blocking or acs)) if (blocking or acs) \
            else "No funciona con Wine"
        ids = g.get("storeIds") or {}
        sid = ids.get("steam") if isinstance(ids, dict) else None
        if sid:
            steam[str(sid)] = reason
        ep = ids.get("epic") if isinstance(ids, dict) else None
        if isinstance(ep, dict):
            for k in ("namespace", "slug"):
                if ep.get(k):
                    epic[str(ep[k])] = reason
        if g.get("name"):
            names[norm_title(g["name"])] = reason
    return {"steam": steam, "epic": epic, "names": names}


def compat_info(download: bool = True) -> Dict[str, Any]:
    try:
        data = json.loads(COMPAT_CACHE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        data = {}
    if download and time.time() - float(data.get("updated") or 0) > 3 * 86400:
        rc, out, _ = run(["/usr/bin/curl", "-sL", "--fail", "-m", "25", AWACY_URL], timeout=35)
        if rc == 0:
            try:
                parsed = parse_awacy(json.loads(out))
                if parsed["steam"] or parsed["names"]:
                    parsed["updated"] = time.time()
                    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
                    COMPAT_CACHE.write_text(json.dumps(parsed, ensure_ascii=False), encoding="utf-8")
                    data = parsed
            except ValueError:
                pass
    steam = dict(data.get("steam") or {})
    steam.update(KNOWN_BROKEN_STEAM)
    for s in ALWAYS_OK_STEAM:
        steam.pop(s, None)
    return {"steam": steam, "epic": dict(data.get("epic") or {}), "names": dict(data.get("names") or {}),
            "updated": data.get("updated") or 0}


def blocked_reason(compat: Dict[str, Any], steam_id: Any = None, epic_ids: Optional[List[str]] = None,
                   title: str = "") -> str:
    if steam_id is not None and str(steam_id) in ALWAYS_OK_STEAM:
        return ""
    if steam_id is not None and str(steam_id) in compat["steam"]:
        return compat["steam"][str(steam_id)]
    for e in epic_ids or []:
        if e and e in compat["epic"]:
            return compat["epic"][e]
    if steam_id is None and title:
        return compat["names"].get(norm_title(title), "")
    return ""



def api_library(cfg: Dict[str, Any]) -> Dict[str, Any]:
    ctx = resolve_context(cfg)
    games = scan_library(ctx) if not ctx["errors"] else []
    # «Tus juegos» es lo que está en la Mac (instalado, bajándose o por actualizar). Un manifiesto que
    # quedó sin instalar no cuenta: ese juego va a «Para descargar».
    games = [g for g in games if g["state"] != "unknown"]
    steam_logged = not ctx["errors"] and steam_logged_in(ctx.get("steam_dir"))
    compat = compat_info(download=False)
    reports = load_reports()["games"]
    for g in games:
        key = "steam:" + g["appid"]
        c = game_compat(compat, reports.get(key) or {}, key, steam_id=g["appid"])
        g["blocked"] = c["blocked"]
        g["retry"] = c["retry"]
        g["compat"] = c["badge"]
    have = {g["appid"] for g in games}
    # Solo lo que puede andar con el motor (sin anti-cheat que bloquee Wine ni juegos que fallan).
    # Los juegos de tu cuenta solo con la sesión de Steam iniciada: sin sesión no se muestra nada guardado.
    owned = [g for g in steam_owned_games(ctx) if g["appid"] not in have
             and not blocked_reason(compat, steam_id=g["appid"])] if steam_logged else []
    return {"steam_running": bool(pgrep(r"steam\.exe")), "games": games, "owned": owned, "errors": ctx["errors"],
            "steam_logged": steam_logged}


def write_process_snapshot() -> None:
    """Guarda en NeoEngine/logs/procesos.txt los procesos del motor (para revisar sin Terminal)."""
    rc, out, _ = run(["ps", "-axww", "-o", "pid=,ppid=,%cpu=,rss=,comm=,args="], timeout=10)
    keep = [ln for ln in out.splitlines()
            if re.search(r"wine|\.exe|steam|epic|neoengine|legendary|caffeinate|cs2_launcher|[A-Za-z]:\\", ln, re.I)
            and "procesos.txt" not in ln and "Claude Helper" not in ln]
    try:
        (NEO_ROOT / "logs").mkdir(parents=True, exist_ok=True)
        (NEO_ROOT / "logs" / "procesos.txt").write_text(
            time.strftime("%H:%M:%S") + "\n" + "\n".join(keep) + "\n", encoding="utf-8")
    except OSError:
        pass


def api_status(cfg: Dict[str, Any]) -> Dict[str, Any]:
    write_process_snapshot()
    if steam_is_stuck():
        reset_engine(cfg, quiet=True)     # Steam colgado sin su wineserver: se destraba solo
    ctx = resolve_context(cfg)
    engine = d3d = ""
    if not ctx["errors"]:
        root = Path(ctx["wine"][0]).resolve().parent.parent
        engine = root.name
        vf = root / "D3DMETAL_VERSION"
        d3d = vf.read_text().strip() if vf.exists() else ""
    running = None
    if pgrep(r"cs2\.exe"):
        running = CS2_APPID
    elif not ctx["errors"]:
        for g in scan_library(ctx):
            if g["state"] == "installed" and g["appid"] != CS2_APPID and game_process_running(g["installdir"]):
                running = g["appid"]
                break
    if running is None:
        installed = epic_installed()
        if installed:
            app = epic_running_exe(installed, run(["ps", "-axo", "args="], timeout=10)[1])
            if app:
                running = "epic:" + app
    pm = run(["pmset", "-g"], timeout=10)[1]
    batt = run(["pmset", "-g", "batt"], timeout=10)[1]
    return {
        "engine": engine, "d3dmetal": d3d, "bottle": str(ctx.get("bottle") or ""),
        "steam_running": bool(pgrep(r"steam\.exe")), "game_running": running,
        "pressure": _sysctl_int("kern.memorystatus_vm_pressure_level"),
        "swap_mb": parse_swap_used_mb(run(["sysctl", "-n", "vm.swapusage"], timeout=5)[1]),
        "low_power": bool(re.search(r"lowpowermode\s+1", pm)), "on_battery": "Battery Power" in batt,
        "errors": ctx["errors"], "pending_report": api_pending_report() if running is None else None,
    }


def _spec_kind(t: Any) -> str:
    if t is bool:
        return "bool"
    if t is int:
        return "int"
    if isinstance(t, list):
        return "choice"
    return "text"


UI_HIDDEN_SETTINGS = {"backend", "wine_bin", "extra_env", "launch_mode", "capture_displays", "avx", "extra_game_args"}


def api_settings(cfg: Dict[str, Any]) -> List[Dict[str, Any]]:
    out = []
    for key, label, t in SETTINGS_SPEC:
        if key in UI_HIDDEN_SETTINGS:
            continue
        v = cfg.get(key, DEFAULT_CONFIG.get(key))
        out.append({"key": key, "label": label, "kind": _spec_kind(t),
                    "choices": t if isinstance(t, list) else None,
                    "value": ("true" if v else "false") if isinstance(v, bool) else str(v)})
    return out


def api_set(cfg: Dict[str, Any], assignments: List[str]) -> Dict[str, Any]:
    spec = {k: t for k, _l, t in SETTINGS_SPEC}
    changed, errors = [], []
    for a in assignments:
        if "=" not in a:
            errors.append("Formato CLAVE=valor: %s" % a)
            continue
        key, val = a.split("=", 1)
        t = spec.get(key)
        if t is None:
            errors.append("Ajuste desconocido: %s" % key)
            continue
        if t is bool:
            v: Any = val.strip().lower() in ("1", "true", "sí", "si", "on", "yes")
        elif t is int:
            if not val.strip().lstrip("-").isdigit():
                errors.append("%s necesita un número" % key)
                continue
            v = int(val.strip())
        elif isinstance(t, list):
            if val not in t:
                errors.append("%s: opciones %s" % (key, "/".join(t)))
                continue
            v = val
        elif t == "res":
            if not (val.lower() == "nativa" or val in RES_PRESETS or re.match(r"^\d{3,4}[xX×]\d{3,4}$", val)):
                errors.append("Resolución inválida: %s" % val)
                continue
            v = val
        else:
            v = val
        cfg[key] = v
        changed.append(key)
    if changed:
        save_config(cfg)
    return {"ok": not errors, "changed": changed, "errors": errors}


def api_last_session() -> Optional[Dict[str, Any]]:
    files: List[Path] = []
    for base in (NEO_ROOT / "logs", CONFIG_DIR):
        if base.is_dir():
            files += list(base.glob("cs2_sesion_*.json"))
    for f in sorted(files, key=lambda p: p.stat().st_mtime, reverse=True):
        try:
            return json.loads(f.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
    return None


def steam_url(cfg: Dict[str, Any], url: str) -> bool:
    """Le pasa un steam:// (install/uninstall/store) al Steam de la botella, abriéndolo si hace falta."""
    ctx = resolve_context(cfg)
    if ctx["errors"]:
        for e in ctx["errors"]:
            bad(e)
        gui_alert("No pude abrir Steam", "\n".join(ctx["errors"]))
        return False
    cmd = list(ctx["wine"]) + [str(ctx["steam_exe"])] + [f for f in STEAM_MIN_FLAGS if f != "-silent"]
    if cfg.get("steam_no_update", True):
        cmd += STEAM_NO_UPDATE_FLAGS
    cmd.append(url)
    if not is_macos():
        print("  " + " ".join(shlex.quote(x) for x in cmd))
        return True
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    WINE_LOG.parent.mkdir(parents=True, exist_ok=True)
    if not pgrep(r"steam\.exe"):
        record_steam_env(ctx["env"])
    with open(str(WINE_LOG), "a") as log:
        subprocess.Popen(cmd, env=dict(os.environ, **ctx["env"]), cwd=str(ctx["steam_dir"]),
                         stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    ok("Steam recibió %s" % url)
    return True


# =====================================================================================
#  Juegos adquiridos en Steam (sin instalar)
# =====================================================================================
def _appinfo_kv(data: bytes, p: int, strings: Optional[List[str]]) -> Tuple[Dict[str, Any], int]:
    """KeyValues binarios de appinfo.vdf (v27/v28 con claves en línea, v29 con tabla de strings)."""
    node: Dict[str, Any] = {}
    while True:
        t = data[p]
        p += 1
        if t in (0x08, 0x0B):
            return node, p
        if strings is not None:
            (ki,) = struct.unpack_from("<I", data, p)
            p += 4
            key = strings[ki] if ki < len(strings) else str(ki)
        else:
            e = data.index(b"\0", p)
            key = data[p:e].decode("utf-8", "replace")
            p = e + 1
        if t == 0x00:
            child, p = _appinfo_kv(data, p, strings)
            node[key] = child
        elif t == 0x01:
            e = data.index(b"\0", p)
            node[key] = data[p:e].decode("utf-8", "replace")
            p = e + 1
        elif t in (0x02, 0x04, 0x06):
            node[key] = struct.unpack_from("<i", data, p)[0]
            p += 4
        elif t == 0x03:
            node[key] = struct.unpack_from("<f", data, p)[0]
            p += 4
        elif t in (0x07, 0x0A):
            node[key] = struct.unpack_from("<Q", data, p)[0]
            p += 8
        elif t == 0x05:
            e = p
            while data[e:e + 2] != b"\0\0":
                e += 2
            node[key] = data[p:e].decode("utf-16-le", "replace")
            p = e + 2
        else:
            raise ValueError("tipo %d desconocido en appinfo" % t)


def read_appinfo(path: Path, wanted: Optional[set] = None) -> Dict[int, Dict[str, Any]]:
    """Lee appcache/appinfo.vdf de Steam: nombre, tipo y sistemas de cada app que el cliente conoce."""
    data = path.read_bytes()
    magic = struct.unpack_from("<I", data, 0)[0]
    strings: Optional[List[str]] = None
    pos = 8
    if magic == 0x07564429:
        (st_off,) = struct.unpack_from("<q", data, 8)
        pos = 16
        (n,) = struct.unpack_from("<I", data, st_off)
        p = st_off + 4
        strings = []
        for _ in range(n):
            e = data.index(b"\0", p)
            strings.append(data[p:e].decode("utf-8", "replace"))
            p = e + 1
    elif magic not in (0x07564428, 0x07564427):
        raise ValueError("appinfo.vdf con formato desconocido (%x)" % magic)
    extra_sha = 0 if magic == 0x07564427 else 20
    out: Dict[int, Dict[str, Any]] = {}
    while pos + 8 <= len(data):
        appid, size = struct.unpack_from("<II", data, pos)
        if appid == 0:
            break
        start = pos + 8
        if wanted is None or appid in wanted:
            kv_start = start + 4 + 4 + 8 + 20 + 4 + extra_sha
            try:
                kv, _ = _appinfo_kv(data, kv_start, strings)
                out[appid] = kv.get("appinfo", kv)
            except (ValueError, IndexError, struct.error):
                pass
        pos = start + size
    return out


STEAM_OWNED_CACHE = CONFIG_DIR / "steam_adquiridos.json"


def steam_owned_games(ctx: Dict[str, Any]) -> List[Dict[str, Any]]:
    """Juegos de tu cuenta de Steam que el cliente ya conoce (appcache/librarycache) y corren en Windows.
    Steam guarda las imágenes de la biblioteca de cada juego que tenés: esa carpeta dice qué tenés,
    y appinfo.vdf da el nombre y el tipo (juego, herramienta, DLC…)."""
    steam_dir = ctx.get("steam_dir")
    if not steam_dir:
        return []
    lc = Path(steam_dir) / "appcache" / "librarycache"
    ai = Path(steam_dir) / "appcache" / "appinfo.vdf"
    if not lc.is_dir() or not ai.exists():
        return []
    try:
        key = "%d-%d-%d" % (ai.stat().st_mtime, ai.stat().st_size, lc.stat().st_mtime)
        cached = json.loads(STEAM_OWNED_CACHE.read_text(encoding="utf-8"))
        if cached.get("key") == key:
            return cached.get("games") or []
    except (OSError, ValueError):
        pass
    ids = {int(n) for n in os.listdir(str(lc)) if n.isdigit()}
    try:
        info = read_appinfo(ai, ids)
    except (OSError, ValueError, struct.error):
        return []
    games: List[Dict[str, Any]] = []
    for appid in ids:
        app = info.get(appid) or {}
        common = app.get("common") or {}
        if str(common.get("type", "")).lower() != "game" or str(appid) in SKIP_APPIDS:
            continue
        oslist = str(common.get("oslist") or "windows")
        if "windows" not in oslist:
            continue
        name = str(common.get("name") or "").strip()
        if not name:
            continue
        img = lc / str(appid) / "header.jpg"
        games.append({"appid": str(appid), "name": name, "image": str(img) if img.exists() else "",
                      "mac_native": "macos" in oslist})
    games.sort(key=lambda g: g["name"].lower())
    try:
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        STEAM_OWNED_CACHE.write_text(json.dumps({"key": key, "games": games}, ensure_ascii=False), encoding="utf-8")
    except OSError:
        pass
    return games


# =====================================================================================
#  Epic Games (legendary) · GTA V Enhanced · Fortnite en la nube
# =====================================================================================
EPIC_BOTTLE = NEO_BOTTLES / "epic"
EPIC_GAMES_DIR = (NEO_ROOT if WINE_UNSAFE_HOME else HOME) / "Games"     # ver _wine_unsafe
LEGENDARY_CFG = Path(os.environ.get("LEGENDARY_CONFIG_PATH") or str(HOME / ".config" / "legendary"))
LEGENDARY_PYLIB = NEO_ROOT / "tools" / "legendary"      # instalación propia (pip --target)
EPIC_LIBRARY_CACHE = CONFIG_DIR / "epic_biblioteca.json"
JOBS_DIR = CONFIG_DIR / "tareas"
# Los instaladores se abren con Wine: con una carpeta de usuario que termina en punto, van junto al motor.
DOWNLOAD_CACHE = (NEO_ROOT if WINE_UNSAFE_HOME else CONFIG_DIR) / "descargas"
NEO_LOGS = NEO_ROOT / "logs"
EPIC_LOGIN_URL = ("https://www.epicgames.com/id/login?redirectUrl=https%3A%2F%2Fwww.epicgames.com%2Fid%2Fapi%2F"
                  "redirect%3FclientId%3D34a02cf8f4414e29b15921876da36f9a%26responseType%3Dcode")
CLOUD_ONLY_EPIC = {"fortnite"}                    # su anti-cheat bloquea Wine: solo en la nube
GTA_ENHANCED_APP = "8769e24080ea413b8ebca3f1b8c50951"
GTA_FLAGS = ["-nobattleye", "-norestrictions", "-nomemrestrict"]
GTA_SIZE_GB = 105
GTA_DOWNLOADS = {
    "vc64": ("https://aka.ms/vs/17/release/vc_redist.x64.exe", "vc_redist.x64.exe",
             ["/install", "/quiet", "/norestart"], "Visual C++ (64 bits)"),
    "vc86": ("https://aka.ms/vs/17/release/vc_redist.x86.exe", "vc_redist.x86.exe",
             ["/install", "/quiet", "/norestart"], "Visual C++ (32 bits)"),
    "rockstar": ("https://gamedownloads.rockstargames.com/public/installer/Rockstar-Games-Launcher.exe",
                 "Rockstar-Games-Launcher.exe", [], "Rockstar Games Launcher"),
}
# EpicGamesLauncher.exe de 1,5 KB (fix «Buy Now»): lanza PlayGTAV.exe como proceso hijo y espera,
# para que Rockstar vea que el juego lo abrió Epic. Fuente C en launcher-app/stub_epic.c.
EPIC_STUB_B64 = "TVp4AAEAAAAEAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAeAAAAA4fug4AtAnNIbgBTM0hVGhpcyBwcm9ncmFtIGNhbm5vdCBiZSBydW4gaW4gRE9TIG1vZGUuJAAAUEUAAGSGAgCM+whrAAAAAAAAAADwACMACwIOAAAEAAAAAAAAAAAAAAAQAAAAEAAAAAAAQAEAAAAAEAAAAAIAAAYAAAAAAAAABgAAAAAAAAAAMAEAAAIAAAAAAAACACCBAAAQAAAAAAAAEAAAAAAAAAAAEAAAAAAAABAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAgxEAACgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAOgRAAA4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAALnRleHQAAACZAgAAABAAAAAEAAAAAgAAAAAAAAAAAAAAAAAAIAAAYC5kYXRhAAAAgAABAAAgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABWV0iD7Fj/FfQBAADHRCRUAAAAAA+3EGaD+iJ1MEiDwAJmZmZmZmYuDx+EAAAAAAAPtwhIg8ACg/kidASFyXXwSI1w/maFyUgPRfDrN0i5AQIAAAEAAADrDw8fgAAAAAAPt1ACSIPAAmaD+iB38g+30kgPo9Fz6UiJxusIDx9AAEiDxgIPtwaD+Al09IP4IHTvhcB1EjH/Mcn/FVkBAAAPtwZmhcB0KkiNDVIPAAAx0maJAUiNegFIgfr9fwAAdxEPt0RWAkiDwQJIifpmhcB130iNFSgPAABmxwR6AADHBRgPAQBoAAAASI0FEQ8BAEiNDXIPAQBIiUwkSEiJRCRAD1fADxFEJDDHRCQoAAAAAMdEJCAAAAAAMclFMcBFMcn/FcoAAACFwHULuQIAAAD/FcMAAABIiw0sDwEAuv//////FckAAABIiw0aDwEASI1UJFT/Fa8AAABIiw0QDwEASIs1gQAAAP/WSIsN+A4BAP/Wi0wkVP8VfAAAAEiDxFhfXsOwEQAAAAAAAAAAAACMEgAA6BEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAzMzMzMwgEgAAAAAAAC4SAAAAAAAAQBIAAAAAAABOEgAAAAAAAGASAAAAAAAAdhIAAAAAAAAAAAAAAAAAACASAAAAAAAALhIAAAAAAABAEgAAAAAAAE4SAAAAAAAAYBIAAAAAAAB2EgAAAAAAAAAAAAAAAAAAAABDbG9zZUhhbmRsZQAAAENyZWF0ZVByb2Nlc3NXAAAAAEV4aXRQcm9jZXNzAAAAR2V0Q29tbWFuZExpbmVXAAAAR2V0RXhpdENvZGVQcm9jZXNzAAAAAFdhaXRGb3JTaW5nbGVPYmplY3QAS0VSTkVMMzIuZGxsAMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzM"


def safe_name(s: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]", "_", s)[:80] or "x"


def find_file_ci(directory: Path, name: str) -> Optional[Path]:
    d = Path(directory)
    if not d.is_dir():
        return None
    low = name.lower()
    for entry in d.iterdir():
        if entry.name.lower() == low:
            return entry
    return None


def path_ci(root: Path, rel: str) -> Optional[Path]:
    """Ruta sin distinguir mayúsculas (las botellas mezclan «Program Files» y «program files»)."""
    cur = Path(root)
    for part in rel.split("/"):
        nxt = find_file_ci(cur, part)
        if nxt is None:
            return None
        cur = nxt
    return cur


def to_win_path(p: Path) -> str:
    return "Z:" + os.path.realpath(str(p)).replace("/", "\\")


def free_gb(path: Path = HOME) -> float:
    try:
        return round(shutil.disk_usage(str(path)).free / 1e9, 1)
    except OSError:
        return 0.0


def _pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def _tail(path: Path, nbytes: int = 16000) -> str:
    try:
        with open(str(path), "rb") as fh:
            fh.seek(0, 2)
            size = fh.tell()
            fh.seek(max(0, size - nbytes))
            return fh.read().decode("utf-8", "replace")
    except OSError:
        return ""


# ---------- tareas en segundo plano (descargas, preparación) ----------
def job_path(key: str) -> Path:
    return JOBS_DIR / (safe_name(key) + ".json")


def job_save(key: str, **fields: Any) -> Dict[str, Any]:
    JOBS_DIR.mkdir(parents=True, exist_ok=True)
    f = job_path(key)
    try:
        cur = json.loads(f.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        cur = {}
    cur.update(fields)
    cur["key"] = key
    f.write_text(json.dumps(cur, ensure_ascii=False), encoding="utf-8")
    return cur


def job_start(key: str, kind: str, title_: str, log: Path) -> Dict[str, Any]:
    return job_save(key, kind=kind, title=title_, pid=os.getpid(), log=str(log), started=time.time(),
                    rc=None, message="", finished=None, paused=False, control="", child=0)


def job_finish(key: str, rc: int, message: str) -> None:
    job_save(key, rc=rc, message=message, finished=time.time())


PROGRESS_RE = re.compile(r"Progress:\s*([\d.]+)%.*?ETA:\s*(\d+:\d+:\d+)")
SPEED_RE = re.compile(r"\+\s*Download\s*-\s*([\d.]+)\s*MiB/s")


def job_status(job: Dict[str, Any]) -> Dict[str, Any]:
    j = dict(job)
    if j.get("paused"):
        j["state"] = "paused"
    elif j.get("rc") is None:
        j["state"] = "running" if _pid_alive(int(j.get("pid") or 0)) else "stopped"
    else:
        j["state"] = "ok" if j["rc"] == 0 else "error"
        if j["state"] == "error" and j.get("kind") == "install" and \
                re.search(r"\(código -\d+\)", str(j.get("message") or "")):
            j["state"] = "stopped"      # la cortó una señal (versión anterior): se puede retomar sola
            j["message"] = ""
    text = _tail(Path(j.get("log") or "/nonexistent"))
    hits = list(PROGRESS_RE.finditer(text))
    m = hits[-1] if hits else None
    j["progress"] = round(float(m.group(1)) / 100.0, 4) if m else None
    j["eta"] = m.group(2) if m else ""
    sp = SPEED_RE.findall(text)
    j["speed"] = "%.1f MB/s" % (float(sp[-1]) * 1.048576) if sp else ""
    if j["state"] == "running" and not j.get("message"):
        lines = [ln.strip() for ln in text.splitlines() if ln.strip().startswith("»")]
        j["message"] = lines[-1].lstrip("» ").strip() if lines else ""
    if j["state"] == "stopped" and not j.get("message"):
        j["message"] = "Se interrumpió. Tocá de nuevo para retomarla donde quedó."
    return j


def jobs_all() -> List[Dict[str, Any]]:
    out = []
    if JOBS_DIR.is_dir():
        for f in JOBS_DIR.glob("*.json"):
            try:
                j = json.loads(f.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            # Las terminadas se muestran 15 minutos y después se olvidan (las interrumpidas, no).
            st = job_status(j)
            if j.get("finished") and time.time() - float(j["finished"]) > 900 and st["state"] != "stopped":
                continue
            out.append(st)
    return sorted(out, key=lambda j: j.get("started") or 0)


def job_running(key: str) -> bool:
    try:
        return job_status(json.loads(job_path(key).read_text(encoding="utf-8")))["state"] == "running"
    except (OSError, ValueError):
        return False


# ---------- legendary ----------
def legendary_cmd() -> Optional[List[str]]:
    if (LEGENDARY_PYLIB / "legendary" / "cli.py").exists():
        return [sys.executable or "/usr/bin/python3", "-m", "legendary.cli"]
    cands = [shutil.which("legendary") or "", str(HOME / ".local/bin/legendary"),
             "/opt/homebrew/bin/legendary", "/usr/local/bin/legendary"]
    cands += sorted(glob.glob(str(HOME / "Library/Python/*/bin/legendary")), reverse=True)
    for c in cands:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return [c]
    return None


def legendary_env() -> Dict[str, str]:
    e = dict(os.environ)
    if (LEGENDARY_PYLIB / "legendary").is_dir():
        e["PYTHONPATH"] = str(LEGENDARY_PYLIB) + (os.pathsep + e["PYTHONPATH"] if e.get("PYTHONPATH") else "")
    e["PYTHONWARNINGS"] = "ignore"       # el aviso NotOpenSSLWarning del Python de macOS
    e["PYTHONIOENCODING"] = "utf-8"
    return e


def legendary_run(args: List[str], timeout: int = 120) -> Tuple[int, str, str]:
    cmd = legendary_cmd()
    if not cmd:
        return 127, "", "legendary no está instalado"
    return run(cmd + args, timeout=timeout, env=legendary_env())


def epic_user() -> str:
    try:
        d = json.loads((LEGENDARY_CFG / "user.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    return str(d.get("displayName") or d.get("account_id") or "Epic") if isinstance(d, dict) else ""


def epic_account_id() -> str:
    try:
        d = json.loads((LEGENDARY_CFG / "user.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    return str(d.get("account_id") or "") if isinstance(d, dict) else ""


def legendary_installed() -> Dict[str, Dict[str, Any]]:
    try:
        d = json.loads((LEGENDARY_CFG / "installed.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    if not isinstance(d, dict):
        return {}
    out = {}
    for k, v in d.items():
        if isinstance(v, dict) and v.get("install_path") and Path(str(v["install_path"])).is_dir():
            out[k] = dict(v, source="legendary")
    return out


# ---------- el programa de Epic Games (como Steam) ----------
EGL_REL = "Program Files (x86)/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe"
EGL_MANIFESTS_REL = "ProgramData/Epic/EpicGamesLauncher/Data/Manifests"
EGL_MSI_URL = ("https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/"
               "EpicGamesLauncherInstaller.msi")
EGL_ARGS = ["-SkipBuildPatchPrereq"]     # sin el instalador de requisitos de Microsoft en cada arranque


def egl_exe() -> Optional[Path]:
    return path_ci(EPIC_BOTTLE / "drive_c", EGL_REL)


def egl_running() -> bool:
    return bool(pgrep(r"EpicGamesLauncher\.exe"))


def egl_installed() -> Dict[str, Dict[str, Any]]:
    """Juegos que instaló el programa de Epic (sus manifiestos .item, como los appmanifest de Steam)."""
    d = path_ci(EPIC_BOTTLE / "drive_c", EGL_MANIFESTS_REL)
    out: Dict[str, Dict[str, Any]] = {}
    if not d:
        return out
    files = list(d.glob("*.item"))
    pend = find_file_ci(d, "Pending")
    if pend and pend.is_dir():
        files += list(pend.glob("*.item"))
    for f in files:
        try:
            m = json.loads(f.read_text(encoding="utf-8", errors="replace"))
        except (OSError, ValueError):
            continue
        app = str(m.get("AppName") or "")
        if not app or (m.get("MainGameAppName") and m.get("MainGameAppName") != app):
            continue                                   # DLC o manifiesto roto
        loc = win_to_unix(EPIC_BOTTLE, str(m.get("InstallLocation") or ""))
        incomplete = f.parent.name.lower() == "pending" or bool(m.get("bIsIncompleteInstall"))
        if app in out and not out[app]["incomplete"]:
            continue
        out[app] = {"app_name": app, "title": str(m.get("DisplayName") or app), "install_path": str(loc or ""),
                    "executable": str(m.get("LaunchExecutable") or ""), "install_size": int(m.get("InstallSize") or 0),
                    "namespace": str(m.get("CatalogNamespace") or ""), "catalog_item_id": str(m.get("CatalogItemId") or ""),
                    "source": "egl", "incomplete": incomplete}
    return out


def epic_installed(include_incomplete: bool = False) -> Dict[str, Dict[str, Any]]:
    """Juegos de Epic en la Mac: los que bajó el launcher (legendary) y los que bajó el programa de Epic."""
    out = legendary_installed()
    for app, g in egl_installed().items():
        if g["incomplete"] and not include_incomplete:
            continue
        out.setdefault(app, g)
    return out


def engine_has_epic_fix() -> bool:
    """¿El kernelbase del motor ya trae el arreglo de ventanas (CEF) para EpicWebHelper.exe?"""
    w = neo_engine_wine()
    if not w:
        return True
    dll = Path(w).resolve().parent.parent / "lib" / "wine" / "x86_64-windows" / "kernelbase.dll"
    try:
        return "EpicWebHelper.exe".encode("utf-16-le") in dll.read_bytes()
    except OSError:
        return True


def egl_app_url(app: str, action: str) -> str:
    """URL com.epicgames.launcher:// (namespace:catálogo:app), como los accesos directos de Epic."""
    g = epic_installed(include_incomplete=True).get(app) or {}
    ns, cat = g.get("namespace") or "", g.get("catalog_item_id") or ""
    if not (ns and cat):
        for c in epic_library_cache().get("games") or []:
            if c.get("app_name") == app:
                ns, cat = ns or c.get("namespace") or "", cat or c.get("catalog_item_id") or ""
    ident = "%s:%s:%s" % (ns, cat, app) if ns and cat else app
    query = "?action=%s" % action + ("&silent=true" if action == "launch" else "")
    return "com.epicgames.launcher://apps/%s%s" % (urllib.parse.quote(ident, safe=""), query)


def egl_command(cfg: Dict[str, Any], ctx: Dict[str, Any], url: str = "") -> List[str]:
    exe = egl_exe()
    args = list(EGL_ARGS) + shlex.split(str(cfg.get("egl_args") or ""))
    return ctx["wine"] + [to_win_path(exe) if exe else "EpicGamesLauncher.exe"] + args + ([url] if url else [])


def egl_open(cfg: Dict[str, Any], url: str = "") -> bool:
    exe = egl_exe()
    if not exe:
        gui_alert("Epic Games no está instalado", "Instalalo desde Descargas → Instalar Epic Games, en el launcher.")
        return False
    ctx = epic_context(cfg)
    if ctx["errors"]:
        gui_alert("No pude abrir Epic Games", "\n".join(ctx["errors"]))
        return False
    if egl_running() and not pgrep("wineserver"):
        reset_engine(cfg, quiet=True)
    if not egl_running():
        apply_registry(cfg, "custom", EPIC_BOTTLE, ctx["env"])
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    log = open(str(NEO_LOGS / "epic_programa.log"), "a")
    log.write("\n[neo] %s abrir %s\n" % (_dt.datetime.now().isoformat(timespec="seconds"), url or "(inicio)"))
    log.flush()
    subprocess.Popen(egl_command(cfg, ctx, url), env=dict(os.environ, **ctx["env"]), cwd=str(exe.parent),
                     stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    return True


def egl_install(cfg: Dict[str, Any]) -> int:
    """Instala el programa de Epic Games en la botella de Epic, igual que Steam en la de CS2."""
    key = "egl-install"
    log = NEO_LOGS / "epic_programa_instalacion.log"
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    job_start(key, "setup", "Programa de Epic Games", log)
    fh = open(str(log), "w")

    def say(msg: str) -> None:
        fh.write("» %s\n" % msg)
        fh.flush()

    try:
        err = ensure_epic_bottle(say)
        if err:
            job_finish(key, 1, err)
            return 1
        if not engine_has_epic_fix() and not (NEO_ROOT / "src").is_dir():
            job_finish(key, 1, "Tu motor no tiene el arreglo para la ventana de Epic: actualizá Neo Launcher. "
                               "Mientras tanto podés bajar y jugar tus juegos de Epic desde la Biblioteca.")
            return 1
        if not engine_has_epic_fix():
            say("Actualizando tu motor para que la ventana de Epic se vea (1 a 3 minutos)…")
            notify("Actualizando tu motor para Epic Games (1 a 3 minutos)…")
            rc, out, e2 = run(["/bin/bash", str(NEO_ROOT / "neo_engine.sh"), "fix"], timeout=5400)
            fh.write((out + e2)[-3000:] + "\n")
            if not engine_has_epic_fix():
                job_finish(key, 1, "No pude actualizar el motor. Detalle en NeoEngine/logs/fix-winecx-26.3.0.log")
                return 1
        ctx = epic_context(cfg)
        if ctx["errors"]:
            job_finish(key, 1, " ".join(ctx["errors"]))
            return 1
        env = dict(os.environ, **ctx["env"])
        if not egl_exe():
            msi = DOWNLOAD_CACHE / "EpicGamesLauncherInstaller.msi"
            if not _download(EGL_MSI_URL, msi, say):
                job_finish(key, 1, "No pude descargar el instalador de Epic. Revisá internet y probá de nuevo.")
                return 1
            say("Instalando el programa de Epic Games…")
            rc, out, e2 = run(ctx["wine"] + ["msiexec", "/i", to_win_path(msi), "/qn"], timeout=1800, env=env)
            fh.write((out + e2)[-2000:] + "\n")
            run([str(Path(ctx["wine"][0]).parent / "wineserver"), "-w"], timeout=600, env=env)
            if not egl_exe():
                try:
                    msi.unlink()        # por si la descarga vino rota: la próxima vez se baja de nuevo
                except OSError:
                    pass
                job_finish(key, 1, "El instalador de Epic terminó sin instalarlo (código %d). Probá de nuevo." % rc)
                return 1
        apply_registry(cfg, "custom", EPIC_BOTTLE, ctx["env"])
        ensure_epic_protocol(ctx)
        job_finish(key, 0, "")
        notify("Epic Games instalado: se abre para que inicies sesión.")
        say("Abriendo Epic Games…")
        egl_open(cfg)
        return 0
    finally:
        fh.close()


def epic_pick_image(meta: Dict[str, Any], tall: bool = False) -> str:
    imgs: Dict[str, str] = {}
    for i in meta.get("keyImages") or []:
        if isinstance(i, dict) and i.get("type") and i.get("url"):
            imgs.setdefault(str(i["type"]), str(i["url"]))
    order = (["DieselGameBoxTall", "OfferImageTall", "Thumbnail", "DieselGameBox"] if tall else
             ["DieselGameBox", "DieselStoreFrontWide", "OfferImageWide", "Featured", "Thumbnail", "DieselGameBoxTall"])
    for k in order:
        if imgs.get(k):
            return imgs[k]
    return next(iter(imgs.values()), "")


def epic_library_cache() -> Dict[str, Any]:
    try:
        d = json.loads(EPIC_LIBRARY_CACHE.read_text(encoding="utf-8"))
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def epic_refresh_library() -> int:
    """legendary list (juegos de Windows de tu cuenta) → caché con nombre e imagen."""
    key = "epic-biblioteca"
    log = NEO_LOGS / "epic_biblioteca.log"
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    job_start(key, "refresh", "Biblioteca de Epic", log)
    rc, out, err = legendary_run(["list", "--platform", "Windows", "--json"], timeout=600)
    log.write_text((err or "")[-20000:], encoding="utf-8")
    games: List[Dict[str, Any]] = []
    error = ""
    if rc == 0:
        try:
            start = out.find("[")
            data = json.loads(out[start:]) if start >= 0 else []
            for g in data:
                meta = g.get("metadata") or {}
                if meta.get("mainGameItem"):        # DLC
                    continue
                app = str(g.get("app_name") or "")
                if not app:
                    continue
                games.append({"app_name": app, "title": str(g.get("app_title") or meta.get("title") or app),
                              "image": epic_pick_image(meta), "tall": epic_pick_image(meta, tall=True),
                              "namespace": str(meta.get("namespace") or ""), "catalog_item_id": str(meta.get("id") or "")})
        except ValueError:
            error = "No pude leer la lista de juegos de Epic."
    else:
        error = epic_error_text(err + out) or "No pude traer tus juegos de Epic."
    games.sort(key=lambda x: x["title"].lower())
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    prev = epic_library_cache()
    keep = prev.get("games") if prev.get("account", "") in ("", epic_account_id()) else None
    payload = {"updated": time.time(), "games": games if not error else (keep or []), "error": error,
               "account": epic_account_id()}
    EPIC_LIBRARY_CACHE.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
    job_finish(key, 0 if not error else 1, error)
    return 0 if not error else 1


def epic_error_text(text: str) -> str:
    m = re.search(r"Not enough available disk space!?\s*([\d.]+)\s*([KMGT]i?B)\s*<\s*([\d.]+)\s*([KMGT]i?B)", text)
    if m:
        def gb(v: str, unit: str) -> float:
            mult = {"K": 1 / 1e6, "M": 1 / 953.674, "G": 1.073741824, "T": 1099.5}[unit[0]]
            return float(v) * mult
        have, need = gb(m.group(1), m.group(2)), gb(m.group(3), m.group(4))
        return "Falta espacio: el juego necesita %.0f GB y hay %.0f GB libres. Liberá %.0f GB y volvé a tocar Descargar." % (
            need, have, max(1.0, need - have + 2))
    low = text.lower()
    if "no saved credentials" in low or "not logged in" in low or "login failed" in low or "invalid_grant" in low:
        return "La sesión de Epic venció: volvé a conectarla en Ajustes → Epic Games."
    if "max retries" in low or "name resolution" in low or "connectionerror" in low or "timed out" in low:
        return "Sin conexión con Epic. Revisá internet y probá de nuevo."
    if "does not own" in low or "not found in" in low or "could not find" in low:
        return "Ese juego no está en tu cuenta de Epic."
    errs = [ln for ln in text.splitlines() if re.search(r"\b(ERROR|FATAL|CRITICAL)\b", ln)]
    if errs:
        return re.sub(r"^\[[^\]]*\]\s*(ERROR|FATAL|CRITICAL):\s*", "", errs[-1].strip())[:240]
    return ""


def epic_login(code: str) -> Dict[str, Any]:
    code = code.strip().strip('"').strip()
    m = re.search(r'"authorizationCode"\s*:\s*"([0-9a-fA-F]{32})"', code)
    if m:
        code = m.group(1)
    if not re.fullmatch(r"[0-9a-fA-F]{32}", code):
        return {"ok": False, "error": "Ese código no parece válido: tiene que tener 32 letras y números."}
    rc, out, err = legendary_run(["auth", "--code", code, "--disable-webview"], timeout=120)
    if rc != 0 and "unrecognized arguments" in (err + out):
        rc, out, err = legendary_run(["auth", "--code", code], timeout=120)
    user = epic_user()
    if rc == 0 and user:
        return {"ok": True, "user": user}
    return {"ok": False, "error": epic_error_text(err + out) or "Epic rechazó el código (dura pocos minutos). Probá de nuevo."}


def epic_logout() -> Dict[str, Any]:
    rc, out, err = legendary_run(["auth", "--delete"], timeout=60)
    return {"ok": rc == 0 or not epic_user()}


def epic_setup() -> int:
    """Instala legendary (cliente de Epic de código abierto, sin interfaz) dentro de NeoEngine."""
    key = "epic-setup"
    log = NEO_LOGS / "epic_setup.log"
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    job_start(key, "setup", "Componente de Epic", log)
    LEGENDARY_PYLIB.mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable or "/usr/bin/python3", "-m", "pip", "install", "--disable-pip-version-check",
           "--upgrade", "--target", str(LEGENDARY_PYLIB), "legendary-gl"]
    with open(str(log), "w") as fh:
        fh.write("» Instalando legendary…\n")
        fh.flush()
        rc = subprocess.call(cmd, stdout=fh, stderr=subprocess.STDOUT)
    ok_ = rc == 0 and bool(legendary_cmd())
    job_finish(key, 0 if ok_ else 1, "" if ok_ else "No pude instalar el componente de Epic. Revisá internet y probá de nuevo.")
    notify("Epic Games listo: ya podés iniciar sesión." if ok_ else "No pude preparar Epic Games.")
    return 0 if ok_ else 1


def epic_title(app: str) -> str:
    inst = epic_installed().get(app)
    if inst and inst.get("title"):
        return str(inst["title"])
    for g in epic_library_cache().get("games") or []:
        if g.get("app_name") == app:
            return str(g.get("title") or app)
    return app


def is_cloud_only(app: str, title_: str = "") -> bool:
    return app.lower() in CLOUD_ONLY_EPIC or title_.strip().lower() in CLOUD_ONLY_EPIC


def is_gta(app: str, title_: str = "") -> bool:
    t = title_.lower()
    return app == GTA_ENHANCED_APP or ("grand theft auto v" in t and "legacy" not in t)


def epic_install(cfg: Dict[str, Any], app: str) -> int:
    title_ = epic_title(app)
    log = NEO_LOGS / ("epic_%s.log" % safe_name(app))
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    if is_cloud_only(app, title_):
        job_start(app, "install", title_, log)
        job_finish(app, 1, "%s no corre con Wine: jugalo en la nube desde la Biblioteca (En la nube)." % title_)
        return 1
    if egl_exe():
        # Como Steam: la descarga la hace el programa de Epic (abre su ventana de instalación).
        notify("Epic Games va a abrir la instalación de %s." % title_)
        return 0 if egl_open(cfg, egl_app_url(app, "install")) else 1
    old_child = int(job_read(app).get("child") or 0)
    if old_child and _pid_alive(old_child) and app in run(["ps", "-p", str(old_child), "-o", "args="], timeout=5)[1]:
        # La descarga sigue (solo se cerró el proceso que la vigilaba): la vuelvo a vigilar, sin duplicarla.
        job_save(app, pid=os.getpid(), rc=None, finished=None, paused=False, control="")
        while _pid_alive(old_child):
            time.sleep(3)
        return epic_install_result(app, title_, log, 0 if app in epic_installed() else 1)
    job_start(app, "install", title_, log)
    cmd = legendary_cmd()
    if not cmd:
        job_finish(app, 1, "Falta el componente de Epic: tocá «Preparar Epic Games».")
        return 1
    if not epic_user():
        job_finish(app, 1, "Iniciá sesión en Epic Games primero.")
        return 1
    EPIC_GAMES_DIR.mkdir(parents=True, exist_ok=True)
    caf = ["/usr/bin/caffeinate", "-i"] if os.path.exists("/usr/bin/caffeinate") else []
    full = caf + cmd + [
        "install", app, "--platform", "Windows", "--base-path", str(EPIC_GAMES_DIR),
        "-y", "--skip-sdl", "--skip-dlcs"]
    notify("Descargando %s…" % title_)
    with open(str(log), "w") as fh:
        fh.write("» Preparando la descarga…\n")
        fh.flush()
        try:
            p = subprocess.Popen(full, stdout=fh, stderr=subprocess.STDOUT, env=legendary_env(),
                                 start_new_session=True)
            job_save(app, child=p.pid)
            rc = p.wait()
        except OSError as e:
            fh.write("ERROR: %s\n" % e)
            rc = 1
        fh.write("\n[neo] %s · la descarga terminó con código %s\n" % (time.strftime("%H:%M:%S"), rc))
    return epic_install_result(app, title_, log, rc)


def epic_install_result(app: str, title_: str, log: Path, rc: int) -> int:
    control = str(job_read(app).get("control") or "")
    if control == "pause":
        job_save(app, paused=True, child=0, message="")
        notify("%s: descarga en pausa." % title_)
        return 0
    if control == "cancel":
        epic_cleanup_partial(app, log)
        notify("Descarga de %s cancelada." % title_)
        return 0
    if rc == 0 and app in epic_installed():
        job_finish(app, 0, "")
        notify("%s está listo para jugar." % title_)
        return 0
    known = epic_error_text(_tail(log, 40000))
    if rc < 0 and not known:
        # La cortó una señal (Mac sin memoria, reinicio, cierre forzado): queda para retomar sola.
        job_save(app, rc=None, finished=None, pid=0, child=0, message="")
        notify("La descarga de %s se interrumpió: se retoma sola al abrir Neo Launcher." % title_)
        return 1
    msg = known or "La descarga se cortó (código %d). Tocá Descargar para retomarla." % rc
    job_finish(app, 1, msg)
    notify(msg, title_)
    return 1


def job_read(key: str) -> Dict[str, Any]:
    try:
        d = json.loads(job_path(key).read_text(encoding="utf-8"))
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def epic_cleanup_partial(app: str, log: Path) -> None:
    """Borra lo que bajó una descarga cancelada (nunca un juego ya instalado) y su tarea."""
    if app not in legendary_installed():
        try:
            (LEGENDARY_CFG / "tmp" / ("%s.resume" % app)).unlink()
        except OSError:
            pass
        hits = list(re.finditer(r"Install path:\s*(.+)", _tail(log, 400000)))
        m = hits[-1] if hits else None
        if m:
            target = Path(m.group(1).strip())
            base = EPIC_GAMES_DIR.resolve()
            try:
                inside = target.resolve() != base and base in target.resolve().parents
            except OSError:
                inside = False
            if inside:
                shutil.rmtree(str(target), ignore_errors=True)
    try:
        job_path(app).unlink()
    except OSError:
        pass


def epic_download_control(app: str, action: str) -> int:
    """Pausa o cancela una descarga de Epic hecha por el launcher (legendary la retoma donde quedó)."""
    j = job_read(app)
    if not j:
        return 1
    st = job_status(j)
    child = int(j.get("child") or 0)
    if st["state"] != "running" or not child or not _pid_alive(child):
        if action == "cancel":                    # en pausa, cortada o con error: solo limpiar
            epic_cleanup_partial(app, Path(j.get("log") or "/nonexistent"))
            notify("Descarga de %s cancelada." % (j.get("title") or app))
            return 0
        return 1
    job_save(app, control=action)
    for sig, wait in ((signal.SIGINT, 12), (signal.SIGTERM, 6), (signal.SIGKILL, 3)):
        try:
            os.killpg(child, sig)
        except OSError:
            break
        t0 = time.time()
        while time.time() - t0 < wait and _pid_alive(child):
            time.sleep(0.5)
        if not _pid_alive(child):
            break
    return 0


def steam_pause_downloads(cfg: Dict[str, Any]) -> int:
    """Steam no deja pausar desde afuera: cerrarlo pausa sus descargas y al abrirlo siguen."""
    if not pgrep(r"steam\.exe"):
        return 0
    ctx = resolve_context(cfg)
    if ctx["errors"]:
        gui_alert("No pude pausar Steam", "\n".join(ctx["errors"]))
        return 1
    run(list(ctx["wine"]) + [str(ctx["steam_exe"]), "-shutdown"], timeout=60, env=dict(os.environ, **ctx["env"]))
    for _ in range(30):
        if not pgrep(r"steam\.exe"):
            break
        time.sleep(1)
    notify("Descargas de Steam en pausa (Steam se cerró). Tocá Reanudar para seguir.")
    return 0


def epic_uninstall(cfg: Dict[str, Any], app: str) -> int:
    title_ = epic_title(app)
    if (epic_installed(include_incomplete=True).get(app) or {}).get("source") == "egl":
        notify("Desinstalalo desde Epic Games: clic derecho en el juego → Administrar → Desinstalar.")
        return 0 if egl_open(cfg) else 1
    log = NEO_LOGS / ("epic_%s.log" % safe_name(app))
    job_start(app, "uninstall", title_, log)
    rc, out, err = legendary_run(["uninstall", app, "-y"], timeout=1800)
    log.write_text(out + err, encoding="utf-8")
    ok_ = rc == 0 and app not in epic_installed()
    job_finish(app, 0 if ok_ else 1, "" if ok_ else (epic_error_text(err + out) or "No pude desinstalarlo."))
    notify(("%s desinstalado." if ok_ else "No pude desinstalar %s.") % title_)
    return 0 if ok_ else 1


# ---------- botella y entorno de Epic ----------
def ensure_epic_bottle(say: Any = None) -> str:
    """Crea ~/NeoEngine/bottles/epic con el motor propio si no existe. Devuelve un error o ''."""
    set_aside_broken_bottle(EPIC_BOTTLE, say)
    if is_bottle(EPIC_BOTTLE):
        return ""
    script = NEO_ROOT / "neo_engine.sh"
    if not script.exists():
        return "No encuentro neo_engine.sh en NeoEngine."
    if say:
        say("Creando la botella de Epic (1 o 2 minutos, solo la primera vez)…")
    notify("Preparando la botella de Epic (1 o 2 minutos, solo la primera vez)…")
    rc, out, err = run(["/bin/bash", str(script), "bottle", "epic"], timeout=1200, env=engine_script_env())
    if rc != 0 or not is_bottle(EPIC_BOTTLE) or bottle_broken(EPIC_BOTTLE):
        return "No pude crear la botella de Epic: %s" % (err or out).strip()[-300:]
    return ""


def epic_context(cfg: Dict[str, Any]) -> Dict[str, Any]:
    ctx: Dict[str, Any] = {"errors": [], "bottle": EPIC_BOTTLE, "backend": "custom"}
    base = wine_base_cmd(cfg, "custom", EPIC_BOTTLE)
    if not base or not Path(base[0]).exists():
        ctx["errors"].append("No encuentro el motor NeoEngine.")
        return ctx
    ctx["wine"] = base
    env = build_env(cfg, "custom", EPIC_BOTTLE)
    env["ROSETTA_ADVERTISE_AVX"] = "1"     # GTA V Enhanced y muchos juegos nuevos exigen AVX/AVX2
    ctx["env"] = env
    return ctx


def _native_dll(p: Optional[Path]) -> bool:
    if not p or not p.exists():
        return False
    try:
        with open(str(p), "rb") as fh:
            head = fh.read(1024)
    except OSError:
        return False
    return head[:2] == b"MZ" and b"Wine builtin DLL" not in head and b"Wine placeholder DLL" not in head


def gta_game(installed: Optional[Dict[str, Dict[str, Any]]] = None) -> Optional[Dict[str, Any]]:
    installed = epic_installed() if installed is None else installed
    best = None
    for app, g in installed.items():
        if is_gta(app, str(g.get("title") or "")):
            if best is None or app == GTA_ENHANCED_APP or "enhanced" in str(g.get("title", "")).lower():
                best = dict(g, app_name=app)
    return best


def gta_status(installed: Dict[str, Dict[str, Any]], library: List[Dict[str, Any]]) -> Dict[str, Any]:
    game = gta_game(installed)
    owned = next((g for g in library if is_gta(g["app_name"], g.get("title", ""))
                  and "enhanced" in g.get("title", "").lower()), None) or \
        next((g for g in library if is_gta(g["app_name"], g.get("title", ""))), None)
    drive = EPIC_BOTTLE / "drive_c"
    sys32 = drive / "windows" / "system32"
    wow = drive / "windows" / "syswow64"
    gdir = Path(game["install_path"]) if game and game.get("install_path") else None
    steps = {
        "bottle": is_bottle(EPIC_BOTTLE),
        "vc64": _native_dll(find_file_ci(sys32, "msvcp140.dll")),
        "vc86": _native_dll(find_file_ci(wow, "msvcp140.dll")),
        "rockstar": bool(path_ci(drive, "Program Files/Rockstar Games/Launcher/Launcher.exe")),
        "socialclub": bool(path_ci(drive, "Program Files/Rockstar Games/Social Club/socialclub.dll")),
    }
    return {
        "app_name": (game or {}).get("app_name") or (owned or {}).get("app_name") or GTA_ENHANCED_APP,
        "title": (game or {}).get("title") or (owned or {}).get("title") or "Grand Theft Auto V Enhanced",
        "owned": bool(owned or game), "installed": bool(gdir and gdir.is_dir()),
        "install_path": str(gdir or ""), "size_gb": GTA_SIZE_GB, "steps": steps,
        "ready": bool(gdir and gdir.is_dir()) and all(steps.values()),
        "image": (owned or {}).get("image") or "",
    }


def _download(url: str, dest: Path, say: Any) -> bool:
    DOWNLOAD_CACHE.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.stat().st_size > 100_000:
        return True
    say("Descargando %s…" % dest.name)
    tmp = dest.with_suffix(dest.suffix + ".part")
    rc, out, err = run(["/usr/bin/curl", "-L", "--fail", "--retry", "3", "-o", str(tmp), url], timeout=1800)
    if rc != 0 or not tmp.exists():
        say("No pude descargar %s: %s" % (dest.name, (err or out).strip()[-200:]))
        return False
    tmp.rename(dest)
    return True


def ensure_epic_protocol(ctx: Dict[str, Any]) -> None:
    """Como Heroic: algunos juegos de Epic comprueban que exista el protocolo com.epicgames.launcher."""
    sysreg = EPIC_BOTTLE / "system.reg"
    try:
        if "com.epicgames.launcher" in sysreg.read_text(encoding="latin-1"):
            return
    except OSError:
        pass
    run(ctx["wine"] + ["reg", "add", "HKEY_CLASSES_ROOT\\com.epicgames.launcher", "/f"], timeout=120,
        env=dict(os.environ, **ctx["env"]))


def gta_setup(cfg: Dict[str, Any]) -> int:
    """Deja la botella de Epic lista para GTA V: Visual C++, Rockstar Games Launcher y Social Club."""
    key = "gta-setup"
    log = NEO_LOGS / "gta_preparacion.log"
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    job_start(key, "setup", "Preparar GTA V", log)
    fh = open(str(log), "w")

    def say(msg: str) -> None:
        fh.write("» %s\n" % msg)
        fh.flush()

    try:
        err = ensure_epic_bottle(say)
        if err:
            job_finish(key, 1, err)
            return 1
        ctx = epic_context(cfg)
        if ctx["errors"]:
            job_finish(key, 1, " ".join(ctx["errors"]))
            return 1
        env = dict(os.environ, **ctx["env"])
        apply_registry(cfg, "custom", EPIC_BOTTLE, ctx["env"])
        st = gta_status(epic_installed(), epic_library_cache().get("games") or [])
        for kind in ("vc64", "vc86", "rockstar"):
            if st["steps"][kind]:
                continue
            url, fname, args, label = GTA_DOWNLOADS[kind]
            exe = DOWNLOAD_CACHE / fname
            if not _download(url, exe, say):
                job_finish(key, 1, "No pude descargar %s. Revisá internet y probá de nuevo." % label)
                return 1
            if kind == "rockstar":
                say("Instalando %s: seguí el instalador que se abrió (Siguiente → Instalar)." % label)
                notify("Seguí el instalador de Rockstar que se abrió: Siguiente → Instalar.")
            else:
                say("Instalando %s…" % label)
            rc, out, e2 = run(ctx["wine"] + [str(exe)] + args, timeout=3600, env=env)
            fh.write((out + e2)[-2000:])
            run([str(Path(ctx["wine"][0]).parent / "wineserver"), "-w"], timeout=600, env=env)
        st = gta_status(epic_installed(), epic_library_cache().get("games") or [])
        if not st["steps"]["socialclub"]:
            gdir = Path(st["install_path"]) if st["installed"] else None
            setup = path_ci(gdir, "Redistributables/Social-Club-Setup.exe") if gdir else None
            if setup:
                say("Instalando Social Club: seguí el instalador que se abrió.")
                notify("Seguí el instalador de Social Club que se abrió.")
                rc, out, e2 = run(ctx["wine"] + [to_win_path(setup)], timeout=3600, env=env)
                run([str(Path(ctx["wine"][0]).parent / "wineserver"), "-w"], timeout=600, env=env)
            else:
                say("Social Club se instala cuando termine la descarga del juego.")
        ensure_epic_protocol(ctx)
        st = gta_status(epic_installed(), epic_library_cache().get("games") or [])
        missing = [k for k, v in st["steps"].items() if not v]
        if not st["installed"] and missing == ["socialclub"]:
            job_finish(key, 0, "Listo. Cuando termine la descarga, tocá Preparar otra vez para instalar Social Club.")
        elif missing:
            names = {"vc64": "Visual C++ 64", "vc86": "Visual C++ 32", "rockstar": "Rockstar Games Launcher",
                     "socialclub": "Social Club", "bottle": "la botella"}
            job_finish(key, 1, "Faltó instalar: %s. Probá de nuevo." % ", ".join(names[m] for m in missing))
            return 1
        else:
            job_finish(key, 0, "")
            notify("GTA V está listo para jugar.")
        return 0
    finally:
        fh.close()


def ascii_epic_name(args: List[str]) -> List[str]:
    """Rockstar se cae con tildes/ñ en -epicusername (solo es visual; identifica por -epicuserid)."""
    out = []
    for a in args:
        m = re.match(r"(?i)^(-epicusername=)(.*)$", a)
        if m and any(ord(c) > 127 for c in m.group(2)):
            norm = unicodedata.normalize("NFKD", m.group(2))
            clean = re.sub(r"\s+", " ", "".join(c for c in norm if 32 <= ord(c) < 127)).strip() or "Player"
            a = m.group(1) + clean
        out.append(a)
    return out


def dedupe(seq: List[str]) -> List[str]:
    seen: set = set()
    out = []
    for a in seq:
        if a not in seen:
            seen.add(a)
            out.append(a)
    return out


def epic_launch_params(app: str) -> Dict[str, Any]:
    rc, out, err = legendary_run(["launch", app, "--json", "--skip-version-check", "--no-wine"], timeout=180)
    if rc != 0:
        raise RuntimeError(epic_error_text(err + out) or "Epic no dejó abrir el juego (código %d)." % rc)
    start = out.find("{")
    try:
        return json.loads(out[start:]) if start >= 0 else {}
    except ValueError:
        raise RuntimeError("No pude leer los datos de lanzamiento de Epic.") from None


def gta_commandline(gdir: Path) -> None:
    """GTA V lee commandline.txt aunque lo abra el Rockstar Launcher o Epic."""
    ct = gdir / "commandline.txt"
    try:
        if ct.exists() and not (gdir / "commandline.txt.neo-backup").exists():
            shutil.copy2(str(ct), str(gdir / "commandline.txt.neo-backup"))
        ct.write_text("\n".join(GTA_FLAGS) + "\n", encoding="utf-8")
    except OSError:
        pass


def build_epic_command(cfg: Dict[str, Any], ctx: Dict[str, Any], app: str, game: Dict[str, Any],
                       params: Dict[str, Any]) -> Tuple[List[str], str, Dict[str, str], str]:
    """Devuelve (comando, carpeta, variables extra, .exe a vigilar)."""
    gdir = Path(str(params.get("game_directory") or game.get("install_path") or ""))
    egl = [str(a) for a in params.get("egl_parameters") or []]
    gp = [str(a) for a in params.get("game_parameters") or []]
    up = [str(a) for a in params.get("user_parameters") or []]
    extra_env = {str(k): str(v) for k, v in (params.get("environment") or {}).items()}
    if is_gta(app, str(game.get("title") or "")):
        play = find_file_ci(gdir, "PlayGTAV.exe")
        if not play:
            raise RuntimeError("No encuentro PlayGTAV.exe en %s." % gdir)
        stub = gdir / "EpicGamesLauncher.exe"
        blob = base64.b64decode(EPIC_STUB_B64)
        if not stub.exists() or stub.read_bytes() != blob:
            stub.write_bytes(blob)
        gta_commandline(gdir)
        args = ascii_epic_name(dedupe(egl + gp + up + GTA_FLAGS))
        cmd = ctx["wine"] + [to_win_path(stub), to_win_path(play)] + args
        return cmd, str(gdir), extra_env, "gta5_enhanced.exe"
    exe = str(params.get("game_executable") or game.get("executable") or "")
    if not exe:
        raise RuntimeError("Epic no informó el ejecutable del juego.")
    exe_path = Path(exe) if os.path.isabs(exe) else gdir / exe.replace("\\", "/").lstrip("/")
    cwd = str(params.get("working_directory") or exe_path.parent)
    cmd = ctx["wine"] + [str(exe_path)] + gp + egl + up
    return cmd, cwd, extra_env, exe_path.name.lower()


def epic_running_exe(installed: Dict[str, Dict[str, Any]], ps_out: str) -> Optional[str]:
    low = ps_out.lower()
    for app, g in installed.items():
        names = ["gta5_enhanced.exe", "playgtav.exe"] if is_gta(app, str(g.get("title") or "")) else []
        exe = str(g.get("executable") or "")
        if exe:
            names.append(Path(exe.replace("\\", "/")).name.lower())
        if any(n and n in low for n in names):
            return app
    return None


def epic_play(cfg: Dict[str, Any], app: str) -> int:
    gkey = "epic:" + app
    cfg = game_cfg(cfg, gkey)          # ajustes propios del juego
    installed = epic_installed()
    game = installed.get(app)
    title_ = epic_title(app)
    if not game:
        gui_alert("%s no está instalado" % title_, "Descargalo desde la Biblioteca.")
        return 1
    if is_gta(app, title_):
        st = gta_status(installed, epic_library_cache().get("games") or [])
        if not st["ready"]:
            gui_alert("Falta preparar GTA V", "En la tarjeta de GTA V de la Biblioteca tocá «Preparar GTA V» (instala Rockstar "
                      "Games Launcher, Social Club y Visual C++ en tu motor).")
            return 1
    err = ensure_epic_bottle()
    if err:
        gui_alert("No pude preparar la botella de Epic", err)
        return 1
    ctx = epic_context(cfg)
    if ctx["errors"]:
        gui_alert("No pude abrir %s" % title_, "\n".join(ctx["errors"]))
        return 1
    notify("Abriendo %s…" % title_)
    cloud = cfg.get("_cloud_saves", True) and game.get("source") != "egl" and bool(epic_cloud_folder(app))
    if cloud:
        msg = epic_sync_saves(app, "bajar")
        if msg:
            info(msg)
    handoff = game.get("source") == "egl"
    if handoff:
        # Como Steam con -applaunch: el programa de Epic abre el juego (y lo actualiza si hace falta).
        exe = egl_exe()
        if not exe:
            gui_alert("Falta el programa de Epic", "%s lo instaló el programa de Epic: instalalo de nuevo desde Descargas." % title_)
            return 1
        if is_gta(app, title_) and game.get("install_path"):
            gta_commandline(Path(game["install_path"]))
        cmd, cwd, extra_env = egl_command(cfg, ctx, egl_app_url(app, "launch")), str(exe.parent), {}
        watch = "gta5_enhanced.exe" if is_gta(app, title_) else \
            Path(str(game.get("executable") or "").replace("\\", "/")).name.lower() or "\0"
    else:
        try:
            params = epic_launch_params(app)
            cmd, cwd, extra_env, watch = build_epic_command(cfg, ctx, app, game, params)
            cmd = cmd + list(cfg.get("_game_args") or [])
        except RuntimeError as e:
            gui_alert("No pude abrir %s" % title_, str(e))
            return 1
    if cfg.get("close_heavy_apps", True):
        offer_close_heavy_apps()
    apply_registry(cfg, "custom", EPIC_BOTTLE, ctx["env"])
    ensure_epic_protocol(ctx)
    env = dict(os.environ, **ctx["env"])
    env.update(extra_env)
    log_path = NEO_LOGS / ("epic_juego_%s.log" % safe_name(app))
    NEO_LOGS.mkdir(parents=True, exist_ok=True)
    caf = None
    try:
        caf = subprocess.Popen(["caffeinate", "-dis", "-w", str(os.getpid())])
    except OSError:
        pass
    game_mode = cfg.get("force_game_mode", True) and set_game_mode("on")
    monitor: Optional[SessionMonitor] = None
    with open(str(log_path), "w") as log:
        masked = [re.sub(r"(?i)^(-AUTH_PASSWORD=|-epicovt=).*", r"\1••••", c) for c in cmd]
        log.write("[neo] %s\n[neo] %s\n\n" % (_dt.datetime.now().isoformat(timespec="seconds"),
                                                " ".join(shlex.quote(c) for c in masked)))
        log.flush()
        proc = subprocess.Popen(cmd, env=env, cwd=cwd, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)

        def running() -> bool:
            out = run(["ps", "-axo", "args="], timeout=10)[1].lower()
            return watch in out

        started = False
        crashed = False
        t_game = 0.0
        dbg_before = set(crash_dialog_pids())
        try:
            # La primera vez Rockstar/Epic pueden actualizarse o pedir sesión: hasta 15 minutos.
            t0 = time.time()
            while time.time() - t0 < 900:
                if running():
                    started = True
                    break
                if proc.poll() is not None and not running() and not handoff:
                    break
                time.sleep(2)
            if not started:
                if proc.poll() is not None and not handoff:
                    gui_alert("%s se cerró al abrir" % title_, "Detalle en NeoEngine/logs/%s" % log_path.name)
                    return 1
                return 0
            t_game = time.time()
            if cfg.get("session_monitor", True):
                monitor = SessionMonitor(session_log_path())
                monitor.start()
            while running():
                new_dbg = set(crash_dialog_pids()) - dbg_before
                if new_dbg:
                    if game_hung([watch]):
                        crashed = True
                        kill_crashed([watch])
                        break
                    dbg_before |= new_dbg
                time.sleep(5)
        finally:
            if monitor:
                monitor.stop()
                monitor.join(3)
                summary = summarize_session(monitor.samples)
                try:
                    monitor.path.with_suffix(".json").write_text(json.dumps({
                        "when": time.strftime("%d/%m %H:%M"), "appid": "epic:" + app, "game": title_,
                        "items": [{"level": lvl, "message": msg} for lvl, msg in summary]}, ensure_ascii=False))
                except OSError:
                    pass
            if caf and caf.poll() is None:
                caf.terminate()
            if game_mode:
                set_game_mode("auto")
            played = time.time() - t_game if started else 0.0
            if cloud and started:
                msg = epic_sync_saves(app, "subir")
                if msg:
                    notify(msg, title_)
            if started or not handoff:      # el programa de Epic puede tardar en actualizar el juego
                finish_session(cfg, gkey, title_, started, played, crashed)
    return 0


def api_epic(cfg: Dict[str, Any]) -> Dict[str, Any]:
    installed = epic_installed(include_incomplete=True)
    cache = epic_library_cache()
    user = epic_user()
    # La lista guardada es de la cuenta con la que se trajo: sin sesión de Epic no se muestra, y con
    # otra cuenta se vuelve a traer (si no, aparecerían juegos de otra persona o de una sesión cerrada).
    if not user:
        cache = {}
    elif cache.get("account") and cache.get("account") != epic_account_id():
        cache = {}
        if not job_running("epic-biblioteca"):
            try:
                subprocess.Popen([sys.executable or "/usr/bin/python3", str(Path(__file__).resolve()),
                                  "--epic-refresh"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 start_new_session=True)
            except OSError:
                pass
    library = cache.get("games") or []
    jobs = {j["key"]: j for j in jobs_all()}
    try:     # estado de las tareas, para revisarlo sin Terminal (también va en el informe de problema)
        NEO_LOGS.mkdir(parents=True, exist_ok=True)
        (NEO_LOGS / "tareas.txt").write_text(time.strftime("%H:%M:%S") + "\n" + "\n".join(
            "%s · %s · %s · rc=%s · %s · %s" % (j["key"], j.get("kind"), j.get("state"), j.get("rc"),
                                               j.get("progress"), j.get("message") or "") for j in jobs.values()) + "\n",
            encoding="utf-8")
    except OSError:
        pass
    compat = compat_info(download=False)
    reports = load_reports()["games"]
    seen = set()
    games = []
    for g in library + [{"app_name": a, "title": v.get("title") or a, "image": "", "tall": ""}
                        for a, v in installed.items()]:
        app = g["app_name"]
        if app in seen:
            continue
        seen.add(app)
        inst = installed.get(app) or {}
        title_ = str(g.get("title") or inst.get("title") or app)
        c = game_compat(compat, reports.get("epic:" + app) or {}, "epic:" + app,
                        epic_ids=[str(g.get("namespace") or inst.get("namespace") or "")], title_=title_,
                        skip_list=is_gta(app, title_) or is_cloud_only(app, title_))
        games.append({
            "app_name": app, "title": title_, "image": g.get("image") or "", "tall": g.get("tall") or "",
            "installed": bool(inst) and not inst.get("incomplete"), "downloading": bool(inst.get("incomplete")),
            "source": str(inst.get("source") or ""), "install_path": str(inst.get("install_path") or ""),
            "size_gb": round(float(inst.get("install_size") or 0) / 1e9, 1),
            "cloud_only": is_cloud_only(app, title_), "is_gta": is_gta(app, title_),
            "blocked": "" if is_cloud_only(app, title_) or is_gta(app, title_) else c["blocked"],
            "retry": c["retry"], "compat": c["badge"],
            "cloud_saves": bool(inst) and inst.get("source") != "egl" and bool(epic_cloud_folder(app)),
            "job": jobs.get(app),
        })
    return {
        "legendary": bool(legendary_cmd()), "user": user, "login_url": EPIC_LOGIN_URL,
        "bottle": is_bottle(EPIC_BOTTLE), "free_gb": free_gb(), "updated": cache.get("updated") or 0,
        "error": cache.get("error") or "", "games": games,
        "gta": gta_status({k: v for k, v in installed.items() if not v.get("incomplete")}, library),
        "jobs": list(jobs.values()),
        "egl": {"installed": bool(egl_exe()), "running": egl_running(), "engine_ready": engine_has_epic_fix()},
    }


# =====================================================================================
#  Ajustes por juego · compatibilidad aprendida · informe de problemas · accesos directos
# =====================================================================================
GAME_SETTINGS_FILE = CONFIG_DIR / "ajustes_juegos.json"
REPORTS_FILE = CONFIG_DIR / "reportes.json"
STEAM_ENV_FILE = CONFIG_DIR / "steam_entorno.json"
LAUNCHER_BUNDLE_ID = "local.neoengine.launcher"
CRASH_SECONDS = 40            # si el juego se cierra antes de esto, cuenta como «se cerró al abrir»
OK_SECONDS = 90               # desde acá, cuenta como partida que anduvo
SYNC_CHOICES = ["msync", "esync", "none"]
SYNC_LABELS = ["Rápida (MSync)", "Compatible (ESync)", "Sin aceleración (la más segura)"]
GAME_SETTING_SPEC: List[Tuple[str, str, Any, str]] = [
    ("metalfx", "DLSS con MetalFX", bool,
     "Si el juego tiene DLSS, lo escala con MetalFX de Apple: más FPS. Después activá DLSS en las opciones del juego."),
    ("hud", "Mostrar FPS (Metal HUD)", bool, "FPS, memoria y tiempo de cada cuadro arriba a la derecha."),
    ("retina", "Modo Retina", bool, "Imagen más nítida a la resolución completa de la pantalla. Cuesta FPS."),
    ("avx", "Anunciar AVX", bool, "Algunos juegos nuevos no abren sin AVX: Rosetta lo emula."),
    ("sync", "Sincronización", SYNC_CHOICES,
     "MSync es la más rápida. Si el juego se traba o se cierra, probá ESync o sin aceleración."),
    ("cloud_saves", "Partidas guardadas en la nube", bool,
     "Baja tus partidas de Epic antes de jugar y las sube al cerrar el juego."),
    ("args", "Opciones de inicio", str, "Se le pasan al juego. Ejemplos: -windowed, -dx11, -skipintro."),
    ("env", "Variables del motor (avanzado)", str, "CLAVE=valor separadas por espacios."),
]
ENV_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def _read_json(path: Path, default: Any) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def _write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(data, ensure_ascii=False, indent=1)
    tmp = path.with_name(path.name + ".tmp")
    try:
        tmp.write_text(text, encoding="utf-8")
        os.replace(str(tmp), str(path))
    except OSError:
        path.write_text(text, encoding="utf-8")


def norm_game_key(key: Any) -> str:
    """«730» o «steam:730» → steam:730 · «Sugar» o «epic:Sugar» → epic:Sugar."""
    k = str(key or "").strip()
    if k.isdigit():
        return "steam:" + k
    if k.startswith(("steam:", "epic:")):
        return k
    return "epic:" + k


def game_defaults(cfg: Dict[str, Any], key: str) -> Dict[str, Any]:
    epic = key.startswith("epic:")
    sync = cfg.get("sync_mode", "msync")
    return {"metalfx": False, "hud": bool(cfg.get("metal_hud")), "retina": bool(cfg.get("retina_mode")),
            "avx": True if epic else bool(cfg.get("avx")),      # Epic: GTA V y muchos juegos nuevos piden AVX
            "sync": sync if sync in SYNC_CHOICES else "msync", "cloud_saves": True, "args": "", "env": ""}


def stored_game_settings(key: str) -> Dict[str, Any]:
    data = _read_json(GAME_SETTINGS_FILE, {})
    v = data.get(key) if isinstance(data, dict) else None
    return dict(v) if isinstance(v, dict) else {}


def game_settings(cfg: Dict[str, Any], key: str) -> Dict[str, Any]:
    vals = game_defaults(cfg, key)
    for k, v in stored_game_settings(key).items():
        if k in vals:
            vals[k] = v
    return vals


def valid_env_tokens(text: str) -> Optional[List[str]]:
    try:
        toks = shlex.split(text)
    except ValueError:
        return None
    if any("=" not in t or not ENV_NAME_RE.match(t.split("=", 1)[0]) for t in toks):
        return None
    return toks


def game_cfg(cfg: Dict[str, Any], key: str) -> Dict[str, Any]:
    """La config general con los ajustes propios del juego encima (no se guarda)."""
    s = game_settings(cfg, key)
    g = dict(cfg)
    g["metal_hud"] = bool(s["hud"]) or bool(cfg.get("_force_hud"))
    g["retina_mode"] = bool(s["retina"])
    g["avx"] = bool(s["avx"])
    if s["sync"] in SYNC_CHOICES:
        g["sync_mode"] = s["sync"]
    extra = [str(cfg.get("extra_env") or "")]
    if s["metalfx"]:
        extra.append("D3DM_ENABLE_METALFX=1")
    if valid_env_tokens(str(s["env"] or "")):
        extra.append(str(s["env"]))
    g["extra_env"] = " ".join(x for x in extra if x.strip())
    try:
        g["_game_args"] = shlex.split(str(s["args"] or ""))
    except ValueError:
        g["_game_args"] = []
    g["_cloud_saves"] = bool(s["cloud_saves"])
    return g


def metalfx_ready() -> bool:
    neo = neo_engine_wine()
    if not neo:
        return False
    w = Path(neo).resolve().parent.parent / "lib" / "wine" / "x86_64-windows"
    a, b = w / "nvngx.dll", w / "nvngx-on-metalfx.dll"
    try:
        return a.exists() and b.exists() and a.stat().st_size == b.stat().st_size
    except OSError:
        return False


def game_set(cfg: Dict[str, Any], key: str, assignments: List[str]) -> Dict[str, Any]:
    spec = {k: t for k, _l, t, _h in GAME_SETTING_SPEC}
    data = _read_json(GAME_SETTINGS_FILE, {})
    if not isinstance(data, dict):
        data = {}
    cur = dict(data.get(key) or {})
    changed: List[str] = []
    errors: List[str] = []
    for a in assignments:
        if a == "__reset__":
            cur = {}
            changed.append("todo")
            continue
        if "=" not in a:
            errors.append("Formato CLAVE=valor: %s" % a)
            continue
        k, v = a.split("=", 1)
        t = spec.get(k)
        if t is None:
            errors.append("Ajuste desconocido: %s" % k)
            continue
        if t is bool:
            val: Any = v.strip().lower() in ("1", "true", "sí", "si", "on", "yes")
        elif isinstance(t, list):
            if v not in t:
                errors.append("%s: opciones %s" % (k, "/".join(t)))
                continue
            val = v
        else:
            val = v.strip()
            if k == "env" and val and valid_env_tokens(val) is None:
                errors.append("Variables inválidas: usá CLAVE=valor separadas por espacios.")
                continue
            if k == "args":
                try:
                    shlex.split(val)
                except ValueError:
                    errors.append("Opciones de inicio inválidas (revisá las comillas).")
                    continue
        if val == game_defaults(cfg, key).get(k):
            cur.pop(k, None)          # igual al general: no hace falta guardarlo
        else:
            cur[k] = val
        changed.append(k)
    if cur:
        data[key] = cur
    else:
        data.pop(key, None)
    if changed:
        _write_json(GAME_SETTINGS_FILE, data)
    return {"ok": not errors, "changed": changed, "errors": errors}


def api_game_settings(cfg: Dict[str, Any], key: str) -> Dict[str, Any]:
    vals = game_settings(cfg, key)
    stored = stored_game_settings(key)
    epic = key.startswith("epic:")
    egl_game = epic and str((epic_installed().get(key[5:]) or {}).get("source") or "") == "egl"
    items = []
    for k, label, t, help_ in GAME_SETTING_SPEC:
        if k == "cloud_saves" and (not epic or egl_game):
            continue          # Steam y el programa de Epic ya sincronizan solos
        v = vals[k]
        items.append({"key": k, "label": label, "kind": _spec_kind(t), "help": help_,
                      "choices": t if isinstance(t, list) else None,
                      "choice_labels": SYNC_LABELS if k == "sync" else None,
                      "value": ("true" if v else "false") if isinstance(v, bool) else str(v),
                      "custom": k in stored})
    note = ""
    if key.startswith("steam:"):
        note = "Si Steam ya está abierto con otros ajustes, se reinicia solo al tocar Jugar."
    return {"key": key, "items": items, "metalfx_ready": metalfx_ready(), "note": note}


# ---- Steam: con qué variables arrancó (para reiniciarlo solo cuando hace falta) ----
def env_signature(env: Dict[str, str]) -> str:
    import hashlib
    keys = sorted(k for k in env if k != "WINEDEBUG")
    return hashlib.md5("\n".join("%s=%s" % (k, env[k]) for k in keys).encode("utf-8")).hexdigest()[:12]


def record_steam_env(env: Dict[str, str]) -> None:
    try:
        _write_json(STEAM_ENV_FILE, {"sig": env_signature(env), "t": time.time()})
    except OSError:
        pass


def steam_env_matches(env: Dict[str, str]) -> Optional[bool]:
    rec = _read_json(STEAM_ENV_FILE, {})
    if not isinstance(rec, dict) or not rec.get("sig"):
        return None
    return rec.get("sig") == env_signature(env)


def any_steam_game_running(ctx: Dict[str, Any]) -> str:
    if pgrep(r"cs2\.exe"):
        return "Counter-Strike 2"
    out = run(["ps", "-axo", "args="], timeout=10)[1].lower()
    for g in scan_library(ctx):
        d = g.get("installdir") or ""
        if d and g["appid"] != CS2_APPID and (("\\common\\%s\\" % d).lower() in out or ("/common/%s/" % d).lower() in out):
            return g["name"]
    return ""


def steam_restart_for(cfg: Dict[str, Any], ctx: Dict[str, Any]) -> bool:
    """Cierra Steam para que vuelva a abrir con las variables de este juego. True si quedó cerrado."""
    quiet_env = dict(os.environ, **ctx["env"])
    quiet_env.update({"WINEMSYNC": "0", "WINEESYNC": "0"})   # el pedido de cierre no depende de la sync
    run(list(ctx["wine"]) + [str(ctx["steam_exe"]), "-shutdown"], timeout=60, env=quiet_env)
    for _ in range(40):
        if not pgrep(r"steam\.exe"):
            break
        time.sleep(1)
    if pgrep(r"steam\.exe"):
        reset_engine(cfg, quiet=True)
    for _ in range(10):
        if not pgrep(r"steam\.exe"):
            break
        time.sleep(1)
    time.sleep(2)          # que su wineserver termine de cerrarse
    return not pgrep(r"steam\.exe")


# ---- Resultado de cada partida y reportes ----
def load_reports() -> Dict[str, Any]:
    data = _read_json(REPORTS_FILE, {})
    if not isinstance(data, dict):
        data = {}
    if not isinstance(data.get("games"), dict):
        data["games"] = {}
    return data


def fmt_minutes(m: int) -> str:
    if m < 60:
        return "%d min" % max(1, m)
    h, mm = divmod(m, 60)
    return "%d h %02d min" % (h, mm) if mm else "%d h" % h


def classify_session(started: bool, seconds: float, crashed: bool) -> str:
    if crashed:
        return "crash_late" if seconds >= OK_SECONDS else "crash"
    if not started:
        return "no_start"
    if seconds < CRASH_SECONDS:
        return "crash"
    if seconds < OK_SECONDS:
        return "short"
    return "ok"


def record_session(key: str, title_: str, outcome: str, seconds: float, ask: bool = True) -> Dict[str, Any]:
    data = load_reports()
    r = data["games"].setdefault(key, {})
    r["title"] = title_
    r["last"] = {"outcome": outcome, "seconds": int(seconds), "when": time.strftime("%d/%m %H:%M")}
    if outcome in ("ok", "crash_late"):
        r["ok_sessions"] = int(r.get("ok_sessions") or 0) + 1
        r["minutes"] = int(r.get("minutes") or 0) + int(seconds // 60)
        r["crashes"] = 0
    elif outcome in ("crash", "no_start"):
        r["crashes"] = int(r.get("crashes") or 0) + 1
        r.pop("force_try", None)
    elif outcome == "short":
        r["minutes"] = int(r.get("minutes") or 0) + int(seconds // 60)
    if ask and (outcome in ("crash", "no_start", "crash_late") or not r.get("user")):
        data["pending"] = {"key": key, "title": title_, "outcome": outcome, "seconds": int(seconds),
                           "when": time.strftime("%d/%m %H:%M")}
    _write_json(REPORTS_FILE, data)
    return r


REPORT_STATES = ["perfecto", "problemas", "no", "reintentar", "descartar", "borrar"]


def set_report(key: str, status: str) -> Dict[str, Any]:
    if status not in REPORT_STATES:
        return {"ok": False, "errors": ["Estado: %s" % "/".join(REPORT_STATES)]}
    data = load_reports()
    r = data["games"].setdefault(key, {})
    if status in ("perfecto", "problemas", "no"):
        r["user"] = status
        r["user_when"] = time.strftime("%d/%m/%Y")
        if status != "no":
            r["crashes"] = 0
        else:
            r.pop("force_try", None)
    elif status == "reintentar":
        if r.get("user") == "no":
            r.pop("user", None)
        r["crashes"] = 0
        r["force_try"] = True
    elif status == "borrar":
        data["games"].pop(key, None)
    if not data["games"].get(key):
        data["games"].pop(key, None)
    if (data.get("pending") or {}).get("key") == key:
        data.pop("pending", None)
    _write_json(REPORTS_FILE, data)
    return {"ok": True, "errors": []}


def local_block(rep: Dict[str, Any]) -> str:
    if rep.get("user") == "no":
        return "Marcaste que no anda con tu motor"
    n = int(rep.get("crashes") or 0)
    if n >= 2:
        last = (rep.get("last") or {}).get("outcome")
        return ("No llegó a abrir %d veces seguidas" if last == "no_start" else "Se cerró al abrir %d veces seguidas") % n
    return ""


def game_compat(compat: Dict[str, Any], rep: Dict[str, Any], key: str, steam_id: Any = None,
                epic_ids: Optional[List[str]] = None, title_: str = "", skip_list: bool = False) -> Dict[str, Any]:
    """Une la lista de anti-cheat, las fallas conocidas y lo que pasó en tus partidas."""
    listed = "" if skip_list else blocked_reason(compat, steam_id=steam_id, epic_ids=epic_ids, title=title_)
    known = steam_id is not None and str(steam_id) in KNOWN_BROKEN_STEAM and listed == KNOWN_BROKEN_STEAM[str(steam_id)]
    retry = False
    if known and rep.get("force_try"):
        listed = ""
    elif known:
        retry = True
    blocked = listed or local_block(rep)
    if blocked and not listed:
        retry = True
    if blocked:
        badge = {"level": "bloqueado", "text": blocked}
    elif rep.get("user") == "perfecto":
        badge = {"level": "perfecto", "text": "Te anduvo perfecto"}
    elif rep.get("user") == "problemas":
        badge = {"level": "problemas", "text": "Anda, con problemas"}
    elif int(rep.get("crashes") or 0) and (rep.get("last") or {}).get("outcome") in ("crash", "no_start"):
        badge = {"level": "falla", "text": "No llegó a abrir la última vez" if rep["last"]["outcome"] == "no_start"
                 else "Se cerró al abrir la última vez"}
    elif int(rep.get("ok_sessions") or 0):
        badge = {"level": "funciona", "text": "Lo jugaste %s con tu motor" % fmt_minutes(int(rep.get("minutes") or 0))}
    elif key == "steam:" + CS2_APPID:
        badge = {"level": "funciona", "text": "Probado con tu motor"}
    else:
        badge = {"level": "sin_probar", "text": "Todavía no lo probaste"}
    badge["custom"] = bool(stored_game_settings(key))
    return {"blocked": blocked, "retry": retry, "badge": badge}


def crash_dialog_pids() -> List[int]:
    """winedbg aparece cuando un programa de Windows se cae: el juego queda colgado esperándolo."""
    return pgrep(r"winedbg(\.exe)?\s+--auto")


def _parse_cpu(t: str) -> float:
    total = 0.0
    days = 0
    if "-" in t:
        d, t = t.split("-", 1)
        days = int(d) if d.isdigit() else 0
    for part in t.split(":"):
        try:
            total = total * 60 + float(part)
        except ValueError:
            return 0.0
    return total + days * 86400


def _cpu_seconds(needles: List[str]) -> Optional[float]:
    low = [x.lower() for x in needles if x]
    out = run(["ps", "-axww", "-o", "time=,args="], timeout=10)[1]
    total, found = 0.0, False
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and any(x in parts[1].lower() for x in low):
            found = True
            total += _parse_cpu(parts[0])
    return total if found else None


def game_hung(needles: List[str], wait: float = 4.0) -> bool:
    """Con winedbg abierto: ¿el juego quedó congelado? (un juego sano gasta CPU; uno caído, nada)."""
    a = _cpu_seconds(needles)
    time.sleep(wait)
    b = _cpu_seconds(needles)
    if a is None or b is None:
        return True
    return (b - a) < 0.25


def kill_crashed(needles: List[str]) -> int:
    """Cierra winedbg y los procesos del juego caído (los que contienen alguna de las rutas)."""
    n = 0
    for pid in crash_dialog_pids():
        try:
            os.kill(pid, 9)
            n += 1
        except OSError:
            pass
    out = run(["ps", "-axww", "-o", "pid=,args="], timeout=10)[1]
    low = [x.lower() for x in needles if x]
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0].isdigit() and any(x in parts[1].lower() for x in low):
            if int(parts[0]) == os.getpid():
                continue
            try:
                os.kill(int(parts[0]), 9)
                n += 1
            except OSError:
                pass
    return n


def reopen_launcher(cfg: Dict[str, Any]) -> None:
    if GUI_MODE and cfg.get("reopen_launcher", True) and is_macos():
        try:
            subprocess.Popen(["/usr/bin/open", "-b", LAUNCHER_BUNDLE_ID], stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        except OSError:
            pass


def finish_session(cfg: Dict[str, Any], key: str, title_: str, started: bool, seconds: float,
                   crashed: bool) -> str:
    outcome = classify_session(started, seconds, crashed)
    try:
        rep = record_session(key, title_, outcome, seconds)
    except OSError:
        rep = {}
    if outcome == "crash":
        warn("%s se cerró al abrir%s." % (title_, " (error del motor)" if crashed else ""))
        notify("%s se cerró al abrir. Podés probar con otros ajustes del juego." % title_, "Neo Launcher")
    elif outcome == "crash_late":
        warn("%s se cayó después de %s (error del motor)." % (title_, fmt_minutes(int(seconds // 60))))
        notify("%s se cayó después de %s." % (title_, fmt_minutes(int(seconds // 60))), "Neo Launcher")
    elif outcome == "no_start":
        warn("%s no llegó a abrir." % title_)
    if int(rep.get("crashes") or 0) >= 2:
        info("Lo marco como que no anda con tu motor (podés volver a probar desde la Biblioteca).")
    reopen_launcher(cfg)
    return outcome


# ---- Partidas guardadas en la nube de Epic (legendary sync-saves) ----
def epic_cloud_folder(app: str) -> str:
    meta = _read_json(LEGENDARY_CFG / "metadata" / ("%s.json" % app), {})
    if not isinstance(meta, dict):
        return ""
    ca = ((meta.get("metadata") or {}).get("customAttributes") or {})
    return str((ca.get("CloudSaveFolder") or {}).get("value") or "")


def legendary_wine_prefix(app: str, bottle: Path) -> None:
    """legendary necesita saber en qué botella están Mis documentos/AppData para encontrar las partidas."""
    import configparser
    path = LEGENDARY_CFG / "config.ini"
    cp = configparser.ConfigParser(interpolation=None)
    cp.optionxform = str        # type: ignore[assignment,method-assign]
    try:
        cp.read(str(path), encoding="utf-8")
    except configparser.Error:
        return
    if cp.has_section(app) and cp.get(app, "wine_prefix", fallback="") == str(bottle):
        return
    if not cp.has_section(app):
        cp.add_section(app)
    cp.set(app, "wine_prefix", str(bottle))
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(str(path), "w", encoding="utf-8") as fh:
            cp.write(fh)
    except OSError:
        pass


def epic_sync_saves(app: str, direction: str) -> str:
    """direction: «bajar» antes de jugar, «subir» al cerrar. Devuelve un texto corto de resultado."""
    if not epic_cloud_folder(app) or not legendary_cmd():
        return ""
    legendary_wine_prefix(app, EPIC_BOTTLE)
    skip = "--skip-upload" if direction == "bajar" else "--skip-download"
    log = NEO_LOGS / ("epic_nube_%s.log" % safe_name(app))
    rc, out, err = legendary_run(["-y", "sync-saves", app, skip, "--accept-path"], timeout=180)
    if rc != 0 and "unrecognized arguments" in (out + err):
        rc, out, err = legendary_run(["-y", "sync-saves", app, skip], timeout=180)
    try:
        NEO_LOGS.mkdir(parents=True, exist_ok=True)
        with open(str(log), "a", encoding="utf-8") as fh:
            fh.write("\n[%s] %s (rc=%s)\n%s\n%s\n" % (time.strftime("%d/%m %H:%M:%S"), direction, rc, out[-4000:], err[-4000:]))
    except OSError:
        pass
    if rc == 0:
        return "Partidas %s" % ("al día" if direction == "bajar" else "subidas a la nube")
    return "No pude sincronizar las partidas (detalle en NeoEngine/logs/%s)" % log.name


# ---- Informe para pedir ayuda (sin Terminal) ----
SECRET_RE = re.compile(r"(?i)((?:auth_password|refresh_token|access_token|exchange_code|authorizationcode|"
                       r"epicovt|password|token)[\"']?\s*[=:]\s*[\"']?)[^\s\"'&,}]+")


def _scrub(text: str) -> str:
    return SECRET_RE.sub(r"\1••••", text)


def _tail_text(path: Path, limit: int) -> str:
    try:
        size = path.stat().st_size
        with open(str(path), "rb") as fh:
            if size > limit:
                fh.seek(size - limit)
            data = fh.read()
    except OSError:
        return ""
    return data.decode("utf-8", errors="replace")


def support_bundle(cfg: Dict[str, Any], dest_dir: Optional[Path] = None) -> Dict[str, Any]:
    import zipfile
    stamp = time.strftime("%Y-%m-%d %H.%M")
    lines = ["Neo Launcher %s · %s" % (VERSION, time.strftime("%d/%m/%Y %H:%M"))]
    for label, cmd in (("macOS", ["sw_vers"]), ("Modelo", ["sysctl", "-n", "hw.model"]),
                       ("Memoria (bytes)", ["sysctl", "-n", "hw.memsize"]), ("Swap", ["sysctl", "-n", "vm.swapusage"]),
                       ("Energía", ["pmset", "-g", "batt"])):
        rc, out, _ = run(cmd, timeout=10)
        lines.append("%s: %s" % (label, " ".join(out.split()) if rc == 0 else "?"))
    lines.append("Espacio libre: %.1f GB" % free_gb())
    neo = neo_engine_wine()
    lines.append("Motor: %s" % (str(Path(neo).resolve().parent.parent) if neo else "no encontrado"))
    if neo:
        vf = Path(neo).resolve().parent.parent / "D3DMETAL_VERSION"
        lines.append("D3DMetal: %s" % (vf.read_text().strip() if vf.exists() else "?"))
    lines.append("MetalFX para DLSS: %s" % ("sí" if metalfx_ready() else "no"))
    lines.append("Botellas: %s" % ", ".join(sorted(b.name for b in NEO_BOTTLES.iterdir() if is_bottle(b)))
                 if NEO_BOTTLES.is_dir() else "Botellas: ninguna")
    lines.append("Programa de Epic: %s · sesión de Epic: %s" % ("sí" if egl_exe() else "no",
                                                              "sí" if epic_user() else "no"))
    files: List[Tuple[str, Path, int]] = []
    if NEO_LOGS.is_dir():
        for p in sorted(NEO_LOGS.iterdir()):
            if p.is_file() and p.suffix.lower() in (".log", ".txt", ".json"):
                files.append(("registros/" + p.name, p, 1_000_000))
    ctx = resolve_context(cfg)
    if ctx.get("steam_dir"):
        for n in ("console_log.txt", "content_log.txt", "gameprocess_log.txt", "connection_log.txt"):
            files.append(("steam/" + n, Path(ctx["steam_dir"]) / "logs" / n, 400_000))
    for name, p in (("ajustes/config.json", CONFIG_FILE), ("ajustes/ajustes_juegos.json", GAME_SETTINGS_FILE),
                    ("ajustes/reportes.json", REPORTS_FILE), ("ajustes/compatibilidad.json", COMPAT_CACHE)):
        files.append((name, p, 2_000_000))
    # Procesos: los del motor completos; del resto, solo el nombre de los que más memoria usan.
    out = run(["ps", "-axww", "-o", "pid=,ppid=,%cpu=,rss=,args="], timeout=10)[1]
    engine = [ln for ln in out.splitlines() if re.search(r"wine|\.exe|steam|epic|neoengine|[A-Za-z]:\\", ln, re.I)]
    rc, top, _ = run(["ps", "-axm", "-o", "rss=,%cpu=,comm="], timeout=10)
    heavy = []
    for ln in top.splitlines()[:25]:
        parts = ln.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit():
            heavy.append("%6.0f MB %5s%%  %s" % (int(parts[0]) / 1024.0, parts[1], os.path.basename(parts[2])))
    procs = _scrub("Motor:\n" + "\n".join(engine) + "\n\nLo que más memoria usa:\n" + "\n".join(heavy) + "\n")
    err = ""
    # El Escritorio puede pedir permiso de macOS: si no se puede, queda en NeoEngine/informes.
    for d in ([dest_dir] if dest_dir else [HOME / "Desktop", NEO_ROOT / "informes"]):
        dest = d / ("Neo Launcher - informe %s.zip" % stamp)
        try:
            d.mkdir(parents=True, exist_ok=True)
            with zipfile.ZipFile(str(dest), "w", zipfile.ZIP_DEFLATED) as z:
                z.writestr("informe.txt", "\n".join(lines) + "\n")
                for arc, p, limit in files:
                    if p.is_file():
                        z.writestr(arc, _scrub(_tail_text(p, limit)))
                z.writestr("procesos.txt", procs)
            return {"ok": True, "path": str(dest), "error": ""}
        except OSError as e:
            err = str(e)
            try:
                dest.unlink()
            except OSError:
                pass
    return {"ok": False, "path": "", "error": err}


# ---- Accesos directos (un .app por juego en el Escritorio) ----
SHORTCUT_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>jugar</string>
<key>CFBundleIconFile</key><string>icono</string>
<key>CFBundleIdentifier</key><string>local.neoengine.juego.%(ident)s</string>
<key>CFBundleName</key><string>%(name)s</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
"""


def _xml(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def shortcut_art(key: str, ctx: Dict[str, Any], work: Path) -> Optional[Path]:
    if key.startswith("steam:") and ctx.get("steam_dir"):
        base = Path(ctx["steam_dir"]) / "appcache" / "librarycache" / key[6:]
        for name in ("library_600x900.jpg", "header.jpg"):
            hits = sorted(base.rglob(name)) if base.is_dir() else []
            if hits:
                return hits[0]
        return None
    if key.startswith("epic:"):
        app = key[5:]
        g = next((x for x in epic_library_cache().get("games") or [] if x.get("app_name") == app), {})
        url = str(g.get("tall") or g.get("image") or "")
        if url.startswith("https://"):
            out = work / "arte.jpg"
            rc, _, _ = run(["/usr/bin/curl", "-sL", "--fail", "-m", "25", "-o", str(out), url], timeout=35)
            if rc == 0 and out.exists() and out.stat().st_size > 1000:
                return out
    return None


def make_icns(src: Path, dest: Path, work: Path) -> bool:
    png = work / "icono.png"
    if run(["sips", "-s", "format", "png", str(src), "--out", str(png)], timeout=30)[0] != 0:
        return False
    rc, out, _ = run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(png)], timeout=15)
    nums = [int(x) for x in re.findall(r"pixel(?:Width|Height):\s*(\d+)", out)]
    if len(nums) == 2:
        side = min(nums)
        run(["sips", "--cropToHeightWidth", str(side), str(side), str(png)], timeout=30)
    run(["sips", "-z", "512", "512", str(png)], timeout=30)
    return run(["sips", "-s", "format", "icns", str(png), "--out", str(dest)], timeout=30)[0] == 0 and dest.exists()


def make_shortcut(cfg: Dict[str, Any], key: str, dest_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Crea <Juego>.app en el Escritorio (o en ~/Aplicaciones/Neo Launcher Juegos si macOS no deja)."""
    dirs = [dest_dir] if dest_dir else [HOME / "Desktop", HOME / "Applications" / "Neo Launcher Juegos"]
    if key.startswith("steam:"):
        appid = key[6:]
        ctx = resolve_context(cfg)
        games = scan_library(ctx) if not ctx["errors"] else []
        g = next((x for x in games if x["appid"] == appid), None)
        if not g:
            return {"ok": False, "path": "", "error": "Ese juego de Steam no está instalado."}
        name = "Counter-Strike 2" if appid == CS2_APPID else g["name"]
        play = ["--play", appid]
    else:
        app = key[5:]
        if app not in epic_installed():
            return {"ok": False, "path": "", "error": "Ese juego de Epic no está instalado."}
        ctx = {}
        name = epic_title(app)
        play = ["--epic-play", app]
    clean = re.sub(r"[/:\\\x00-\x1f]+", " ", name).strip()[:60] or "Juego"
    err = ""
    for d in dirs:
        r = _write_shortcut(d / ("%s.app" % clean), key, clean, play, ctx)
        if r["ok"]:
            return r
        err = r["error"]
    return {"ok": False, "path": "", "error": err}


def _write_shortcut(bundle: Path, key: str, clean: str, play: List[str], ctx: Dict[str, Any]) -> Dict[str, Any]:
    import tempfile
    if bundle.exists():
        shutil.rmtree(str(bundle), ignore_errors=True)
    macos = bundle / "Contents" / "MacOS"
    res = bundle / "Contents" / "Resources"
    try:
        macos.mkdir(parents=True, exist_ok=True)
        res.mkdir(parents=True, exist_ok=True)
        (bundle / "Contents" / "Info.plist").write_text(SHORTCUT_PLIST % {
            "ident": re.sub(r"[^A-Za-z0-9]+", "-", key).strip("-").lower(), "name": _xml(clean)}, encoding="utf-8")
        args = " ".join(shlex.quote(a) for a in play + ["--gui"])
        log = NEO_LOGS / "neo_launcher_juego.log"
        # macOS cierra lo que abrió una app cuando esa app termina: el juego corre como tarea de launchd.
        task = {"Label": "__LABEL__", "RunAtLoad": True, "KeepAlive": False, "AbandonProcessGroup": True,
                "ProcessType": "Interactive", "WorkingDirectory": str(HOME),
                "ProgramArguments": [sys.executable or "/usr/bin/python3", "-u", str(NEO_ROOT / "cs2_launcher.py")]
                + play + ["--gui"],
                "StandardOutPath": str(log), "StandardErrorPath": str(log),
                "EnvironmentVariables": {"HOME": str(HOME), "LANG": os.environ.get("LANG") or "es_AR.UTF-8",
                                         "PATH": "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"}}
        (res / "tarea.plist").write_bytes(plistlib.dumps(task))
        script = ("#!/bin/bash\n# Acceso directo creado por Neo Launcher: abre %s con tu motor.\n"
                  "LOGS=\"$HOME/NeoEngine/logs\"; DIR=\"$HOME/Library/Application Support/CS2Launcher/tareas\"\n"
                  "mkdir -p \"$LOGS\" \"$DIR\"; : > \"$LOGS/neo_launcher_juego.log\"\n"
                  "LABEL=\"local.neoengine.tarea.$(/bin/date +%%s)$$\"\n"
                  "/usr/bin/sed \"s/__LABEL__/$LABEL/\" \"$(dirname \"$0\")/../Resources/tarea.plist\" > \"$DIR/$LABEL.plist\"\n"
                  "/bin/launchctl bootstrap \"gui/$(/usr/bin/id -u)\" \"$DIR/$LABEL.plist\" 2>/dev/null && exit 0\n"
                  "nohup %s -u \"$HOME/NeoEngine/cs2_launcher.py\" %s "
                  "> \"$LOGS/neo_launcher_juego.log\" 2>&1 < /dev/null &\n") % (
                      clean, shlex.quote(sys.executable or "/usr/bin/python3"), args)
        exe = macos / "jugar"
        exe.write_text(script, encoding="utf-8")
        exe.chmod(0o755)
    except OSError as e:
        return {"ok": False, "path": "", "error": str(e)}
    with tempfile.TemporaryDirectory() as td:
        art = shortcut_art(key, ctx, Path(td))
        if not (art and is_macos() and make_icns(art, res / "icono.icns", Path(td))):
            for fallback in (NEO_ROOT / "launcher-app" / "AppIcon.icns",):
                if fallback.exists():
                    shutil.copyfile(str(fallback), str(res / "icono.icns"))
                    break
    if is_macos():
        run(["/usr/bin/codesign", "--force", "--sign", "-", str(bundle)], timeout=30)
        run(["/usr/bin/touch", str(bundle)], timeout=5)     # que el Finder muestre el ícono nuevo
    return {"ok": True, "path": str(bundle), "error": ""}


def api_pending_report() -> Optional[Dict[str, Any]]:
    p = load_reports().get("pending")
    return p if isinstance(p, dict) and p.get("key") else None


# =====================================================================================
#  Assetto Corsa: su menú (.NET + CEF3) no anda con Wine Mono → Neo Launcher arma la carrera
#  (race.ini) y abre directo la simulación (acs.exe), que sí anda con D3DMetal.
# =====================================================================================
AC_APPID = "244210"
AC_LAST_FILE = CONFIG_DIR / "assetto_corsa.json"
AC_CACHE_FILE = CONFIG_DIR / "assetto_corsa_contenido.json"
AC_MODES = {          # modo → (TYPE de race.ini, dónde arranca, nombre)
    "practica": (1, "PIT", "Práctica"),
    "carrera": (3, "START", "Carrera"),
    "hotlap": (4, "HOTLAP_START", "Vuelta rápida"),
    "drift": (6, "PIT", "Drift"),
}
AC_TIMES = {"manana": -64, "mediodia": 0, "tarde": 48}      # ángulo del sol de race.ini (aprox. 9 h, 13 h, 17 h)
AC_ASSISTS = {
    "todas": {"IDEAL_LINE": 1, "AUTO_BLIP": 1, "STABILITY_CONTROL": 100, "AUTO_BRAKE": 0, "ABS": 2,
              "TRACTION_CONTROL": 2, "AUTO_CLUTCH": 1},
    "algunas": {"IDEAL_LINE": 0, "AUTO_BLIP": 1, "STABILITY_CONTROL": 0, "AUTO_BRAKE": 0, "ABS": 1,
                "TRACTION_CONTROL": 1, "AUTO_CLUTCH": 1},
    "ninguna": {"IDEAL_LINE": 0, "AUTO_BLIP": 0, "STABILITY_CONTROL": 0, "AUTO_BRAKE": 0, "ABS": 0,
                "TRACTION_CONTROL": 0, "AUTO_CLUTCH": 0},
}
AC_DEFAULTS = {"car": "lotus_elise_sc", "skin": "", "track": "magione", "layout": "", "mode": "practica",
               "opponents": 5, "laps": 5, "ai_level": 90, "assists": "todas", "auto_shift": True,
               "time": "mediodia"}


def ac_game_dir(ctx: Dict[str, Any]) -> Optional[Path]:
    if ctx.get("errors") or not ctx.get("steam_dir"):
        return None
    g = next((x for x in scan_library(ctx) if x["appid"] == AC_APPID), None)
    if not g:
        return None
    for lib in steam_libraries(ctx["bottle"], ctx["steam_dir"]):
        d = lib / "steamapps" / "common" / g["installdir"]
        if (d / "acs.exe").exists():
            return d
    return None


def _load_ui_json(path: Path) -> Dict[str, Any]:
    """Los ui_*.json de Kunos traen saltos de línea dentro de los textos y a veces comas de más."""
    try:
        text = path.read_bytes().decode("utf-8-sig", errors="replace")
    except OSError:
        return {}
    try:
        d = json.loads(text, strict=False)
        return d if isinstance(d, dict) else {}
    except ValueError:
        out: Dict[str, Any] = {}
        for k in ("name", "brand", "class", "length", "pitboxes"):
            m = re.search(r'"%s"\s*:\s*"([^"]*)"' % k, text)
            if m:
                out[k] = m.group(1)
        return out


def _as_int(v: Any, default: int = 0) -> int:
    m = re.search(r"\d+", str(v or ""))
    return int(m.group(0)) if m else default


def ac_scan_content(acdir: Path) -> Dict[str, Any]:
    cars, tracks = [], []
    cdir, tdir = acdir / "content" / "cars", acdir / "content" / "tracks"
    for d in sorted(cdir.iterdir()) if cdir.is_dir() else []:
        ui = d / "ui" / "ui_car.json"          # los autos de DLC que no tenés solo traen dlc_ui_car.json
        if not ui.exists() or not ((d / "data.acd").exists() or (d / "data").is_dir()):
            continue
        info = _load_ui_json(ui)
        skins = sorted(s.name for s in (d / "skins").iterdir() if s.is_dir()) if (d / "skins").is_dir() else []
        if not skins:
            continue
        cars.append({"id": d.name, "name": str(info.get("name") or d.name).strip(),
                     "brand": str(info.get("brand") or "").strip(), "cls": str(info.get("class") or "").strip(),
                     "skins": skins})
    for d in sorted(tdir.iterdir()) if tdir.is_dir() else []:
        if not d.is_dir():
            continue
        layouts: List[Tuple[str, Path]] = []
        if (d / "ui" / "ui_track.json").exists():
            layouts.append(("", d / "ui" / "ui_track.json"))
        elif (d / "ui").is_dir():
            for sub in sorted((d / "ui").iterdir()):
                if (sub / "ui_track.json").exists() and ((d / sub.name).is_dir() or (d / ("models_%s.ini" % sub.name)).exists()):
                    layouts.append((sub.name, sub / "ui_track.json"))
        for layout, ui in layouts:
            info = _load_ui_json(ui)
            name = str(info.get("name") or d.name).strip()
            tracks.append({"id": d.name, "layout": layout, "name": name,
                           "length": _as_int(info.get("length")), "pits": _as_int(info.get("pitboxes"), 12) or 12})
    cars.sort(key=lambda c: (c["brand"].lower(), c["name"].lower()))
    tracks.sort(key=lambda t: t["name"].lower())
    return {"cars": cars, "tracks": tracks}


def ac_content(acdir: Path) -> Dict[str, Any]:
    sig = []
    for sub in ("cars", "tracks"):
        p = acdir / "content" / sub
        try:
            sig.append("%s:%d" % (sub, int(p.stat().st_mtime)))
        except OSError:
            sig.append(sub + ":0")
    cache = _read_json(AC_CACHE_FILE, {})
    if isinstance(cache, dict) and cache.get("sig") == sig and cache.get("dir") == str(acdir):
        return cache["data"]
    data = ac_scan_content(acdir)
    try:
        _write_json(AC_CACHE_FILE, {"sig": sig, "dir": str(acdir), "data": data})
    except OSError:
        pass
    return data


def ac_last() -> Dict[str, Any]:
    v = dict(AC_DEFAULTS)
    stored = _read_json(AC_LAST_FILE, {})
    if isinstance(stored, dict):
        v.update({k: stored[k] for k in AC_DEFAULTS if k in stored})
    return v


def ac_validate(opts: Dict[str, Any], content: Dict[str, Any]) -> Dict[str, Any]:
    o = dict(AC_DEFAULTS)
    o.update({k: opts[k] for k in AC_DEFAULTS if k in opts})
    cars = {c["id"]: c for c in content["cars"]}
    if o["car"] not in cars:
        o["car"] = AC_DEFAULTS["car"] if AC_DEFAULTS["car"] in cars else (content["cars"][0]["id"] if content["cars"] else "")
    skins = cars.get(o["car"], {}).get("skins") or []
    if o["skin"] not in skins:
        o["skin"] = skins[0] if skins else ""
    tr = [t for t in content["tracks"] if t["id"] == o["track"] and t["layout"] == o["layout"]]
    if not tr:
        tr = [t for t in content["tracks"] if t["id"] == AC_DEFAULTS["track"]] or content["tracks"][:1]
        if tr:
            o["track"], o["layout"] = tr[0]["id"], tr[0]["layout"]
    o["mode"] = o["mode"] if o["mode"] in AC_MODES else "practica"
    pits = tr[0]["pits"] if tr else 12
    o["opponents"] = max(0, min(int(o["opponents"] or 0), pits - 1, 15)) if o["mode"] == "carrera" else 0
    o["laps"] = max(1, min(int(o["laps"] or 5), 99))
    o["ai_level"] = max(70, min(int(o["ai_level"] or 90), 100))
    o["assists"] = o["assists"] if o["assists"] in AC_ASSISTS else "todas"
    o["auto_shift"] = bool(o["auto_shift"])
    o["time"] = o["time"] if o["time"] in AC_TIMES else "mediodia"
    return o


def ac_race_ini(o: Dict[str, Any], content: Dict[str, Any]) -> str:
    stype, spawn, sname = AC_MODES[o["mode"]]
    car = next(c for c in content["cars"] if c["id"] == o["car"])
    n = 1 + o["opponents"]
    lines = ["[HEADER]", "VERSION=1", "",
             "[RACE]", "TRACK=%s" % o["track"], "CONFIG_TRACK=%s" % o["layout"], "MODEL=%s" % o["car"],
             "MODEL_CONFIG=", "CARS=%d" % n, "AI_LEVEL=%d" % o["ai_level"], "FIXED_SETUP=0",
             "PENALTIES=%d" % (1 if o["mode"] == "carrera" else 0), "JUMP_START_PENALTY=0", "",
             "[SESSION_0]", "NAME=%s" % sname, "TYPE=%d" % stype,
             "LAPS=%d" % (o["laps"] if o["mode"] == "carrera" else 0), "DURATION_MINUTES=0",
             "SPAWN_SET=%s" % spawn, "",
             "[CAR_0]", "SETUP=", "SKIN=%s" % o["skin"], "MODEL=-", "MODEL_CONFIG=", "BALLAST=0", "RESTRICTOR=0",
             "DRIVER_NAME=Jugador", "NATIONALITY=ARG", "NATION_CODE=ARG", ""]
    skins = car["skins"]
    for i in range(1, n):
        lines += ["[CAR_%d]" % i, "SETUP=", "SKIN=%s" % skins[i % len(skins)], "MODEL=%s" % o["car"],
                  "MODEL_CONFIG=", "BALLAST=0", "RESTRICTOR=0", "AI_LEVEL=%d" % o["ai_level"],
                  "AI_AGGRESSION=0", "DRIVER_NAME=Piloto %d" % i, "NATIONALITY=ITA", "NATION_CODE=ITA", ""]
    lines += ["[LIGHTING]", "SUN_ANGLE=%d" % AC_TIMES[o["time"]], "TIME_MULT=1", "CLOUD_SPEED=0.2", "",
              "[WEATHER]", "NAME=3_clear", "",
              "[TEMPERATURE]", "AMBIENT=24", "ROAD=30", "",
              "[WIND]", "SPEED_KMH_MIN=0", "SPEED_KMH_MAX=0", "DIRECTION_DEG=0", "",
              "[DYNAMIC_TRACK]", "SESSION_START=95", "SESSION_TRANSFER=90", "RANDOMNESS=0", "LAP_GAIN=10", "",
              "[GROOVE]", "VIRTUAL_LAPS=10", "MAX_LAPS=30", "STARTING_LAPS=0", "",
              "[GHOST_CAR]", "RECORDING=1", "PLAYING=%d" % (1 if o["mode"] == "hotlap" else 0),
              "SECONDS_ADVANTAGE=0", "LOAD=1", "FILE=", "ENABLED=0", "",
              "[REPLAY]", "FILENAME=", "ACTIVE=0", "",
              "[LAP_INVALIDATOR]", "ALLOWED_TYRES_OUT=-1", "",
              "[REMOTE]", "ACTIVE=0", "SERVER_IP=", "SERVER_PORT=", "NAME=", "TEAM=", "GUID=", "REQUESTED_CAR=",
              "PASSWORD=", "",
              "[BENCHMARK]", "ACTIVE=0", "",
              "[RESTART]", "ACTIVE=0", ""]
    return "\r\n".join(lines)


def _ini_set(text: str, section: str, values: Dict[str, Any]) -> str:
    """Cambia claves de una sección de un .ini manteniendo el resto (y la crea si no está)."""
    out, cur, done = [], "", set()
    lines = text.splitlines()
    for ln in lines:
        m = re.match(r"^\s*\[([^\]]+)\]", ln)
        if m:
            if cur.upper() == section.upper():
                out += ["%s=%s" % (k, v) for k, v in values.items() if k not in done]
                done.update(values)
            cur = m.group(1)
            out.append(ln)
            continue
        km = re.match(r"^\s*([A-Za-z0-9_]+)\s*=", ln)
        if cur.upper() == section.upper() and km and km.group(1) in values:
            out.append("%s=%s" % (km.group(1), values[km.group(1)]))
            done.add(km.group(1))
            continue
        out.append(ln)
    if cur.upper() == section.upper():
        out += ["%s=%s" % (k, v) for k, v in values.items() if k not in done]
        done.update(values)
    if any(k not in done for k in values):
        out += ["", "[%s]" % section] + ["%s=%s" % (k, v) for k, v in values.items() if k not in done]
    return "\r\n".join(out) + "\r\n"


def ac_docs_cfg(ctx: Dict[str, Any]) -> Path:
    users = Path(ctx["bottle"]) / "drive_c" / "users"
    cands = [u for u in sorted(users.iterdir()) if u.is_dir() and u.name.lower() != "public"] if users.is_dir() else []
    user = next((u for u in cands if u.name == "crossover"), cands[0] if cands else users / "crossover")
    return user / "Documents" / "Assetto Corsa" / "cfg"


def screen_size() -> Tuple[int, int]:
    rc, out, _ = run(["system_profiler", "SPDisplaysDataType"], timeout=20)
    m = re.search(r"UI Looks like:\s*(\d+)\s*x\s*(\d+)", out) or re.search(r"Resolution:\s*(\d+)\s*x\s*(\d+)", out)
    return (int(m.group(1)), int(m.group(2))) if m else (1440, 900)


def ac_prepare(ctx: Dict[str, Any], acdir: Path, o: Dict[str, Any], content: Dict[str, Any]) -> Path:
    """Escribe la configuración de la carrera donde la lee acs.exe (Documentos/Assetto Corsa/cfg)."""
    docs = ac_docs_cfg(ctx)
    docs.mkdir(parents=True, exist_ok=True)
    for src in sorted((acdir / "cfg").glob("*.ini")):      # primera vez: los valores de fábrica del juego
        dst = docs / src.name
        if not dst.exists():
            shutil.copyfile(str(src), str(dst))
    (docs / "race.ini").write_text(ac_race_ini(o, content), encoding="utf-8")
    a = dict(AC_ASSISTS[o["assists"]])
    a["AUTO_SHIFTER"] = 1 if o["auto_shift"] else 0
    ap = docs / "assists.ini"
    ap.write_text(_ini_set(ap.read_text(encoding="utf-8", errors="replace") if ap.exists() else "", "ASSISTS", a),
                  encoding="utf-8")
    vp = docs / "video.ini"
    vt = vp.read_text(encoding="utf-8", errors="replace") if vp.exists() else ""
    if not re.search(r"(?mi)^\s*WIDTH\s*=", vt):
        w, h = screen_size()     # la primera vez: pantalla completa a la resolución de la Mac, calidad pareja para 8 GB
        vt = _ini_set(vt, "VIDEO", {"WIDTH": w, "HEIGHT": h, "REFRESH": 60, "FULLSCREEN": 1, "VSYNC": 0,
                                     "AASAMPLES": 2, "ANISOTROPIC": 4, "SHADOW_MAP_SIZE": 1024, "FPS_CAP_MS": 0})
        vt = _ini_set(vt, "ASSETTOCORSA", {"WORLD_DETAIL": 4})
        vt = _ini_set(vt, "MIRROR", {"SIZE": 256, "HQ": 0})
        vt = _ini_set(vt, "CUBEMAP", {"SIZE": 256, "FACES_PER_FRAME": 0, "FARPLANE": 300})
        vt = _ini_set(vt, "POST_PROCESS", {"QUALITY": 2, "GLARE": 2, "DOF": 0})
        vp.write_text(vt, encoding="utf-8")
    # Sin el menú, acs.exe se identifica con Steam por este archivo (Steam tiene que estar abierto).
    (acdir / "steam_appid.txt").write_text(AC_APPID, encoding="ascii")
    return docs


def api_ac(cfg: Dict[str, Any]) -> Dict[str, Any]:
    ctx = resolve_context(cfg)
    acdir = ac_game_dir(ctx)
    if not acdir:
        return {"installed": False, "cars": [], "tracks": [], "last": AC_DEFAULTS, "modes": []}
    content = ac_content(acdir)
    return {"installed": True, "cars": content["cars"], "tracks": content["tracks"],
            "last": ac_validate(ac_last(), content),
            "modes": [{"id": k, "name": v[2]} for k, v in AC_MODES.items()]}


def ac_play(cfg: Dict[str, Any], opts: Optional[Dict[str, Any]] = None) -> int:
    gkey = "steam:" + AC_APPID
    cfg = game_cfg(cfg, gkey)
    ctx = resolve_context(cfg)
    acdir = ac_game_dir(ctx)
    if not acdir:
        gui_alert("Assetto Corsa no está instalado", "Instalalo desde la Biblioteca y volvé a intentar.")
        return 1
    content = ac_content(acdir)
    o = ac_validate(dict(ac_last(), **(opts or {})), content)
    if not o["car"] or not o["track"]:
        gui_alert("Assetto Corsa", "No encontré autos o pistas instalados.")
        return 1
    try:
        _write_json(AC_LAST_FILE, o)
    except OSError:
        pass
    title("Assetto Corsa · %s" % AC_MODES[o["mode"]][2])
    try:
        docs = ac_prepare(ctx, acdir, o, content)
        ok("Carrera preparada en %s" % docs)
    except OSError as e:
        bad("No pude escribir la configuración de Assetto Corsa: %s" % e)
        gui_alert("Assetto Corsa", "macOS no dejó guardar la configuración en Documentos/Assetto Corsa.\n"
                  "Si apareció un aviso pidiendo acceso a Documentos, tocá «Permitir» y volvé a intentar.")
        return 1
    env = dict(os.environ, **ctx["env"])
    env.update({"SteamAppId": AC_APPID, "SteamGameId": AC_APPID})
    if steam_is_stuck():
        reset_engine(cfg, quiet=True)
    if not pgrep(r"steam\.exe"):
        info("Abro Steam (Assetto Corsa lo necesita para verificar que es tuyo)…")
        record_steam_env(ctx["env"])
        cmd = list(ctx["wine"]) + [str(ctx["steam_exe"])] + STEAM_MIN_FLAGS
        if cfg.get("steam_no_update", True):
            cmd += STEAM_NO_UPDATE_FLAGS
        with open(str(WINE_LOG), "a") as log:
            subprocess.Popen(cmd, env=env, cwd=str(ctx["steam_dir"]), stdout=log, stderr=subprocess.STDOUT,
                             start_new_session=True)
        clog = Path(ctx["steam_dir"]) / "logs" / "connection_log.txt"
        t0 = time.time()
        while time.time() - t0 < 120:       # espera a que Steam inicie sesión
            time.sleep(3)
            if clog.exists() and clog.stat().st_mtime > t0 and "Logged On" in _tail(clog, 20000):
                break
        time.sleep(5)
    apply_registry(cfg, ctx["backend"], ctx["bottle"], ctx["env"])
    caf = None
    if is_macos() and shutil.which("caffeinate"):
        caf = subprocess.Popen(["caffeinate", "-dis"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    game_mode = cfg.get("force_game_mode", True) and set_game_mode("on")
    log_path = NEO_LOGS / "assetto_corsa.log"
    dbg_before = set(crash_dialog_pids())
    needles = ["\\assettocorsa\\acs.exe", "/assettocorsa/acs.exe", "acs.exe"]
    started, crashed, t_game = False, False, 0.0
    monitor: Optional[SessionMonitor] = None
    try:
        with open(str(log_path), "w") as fh:
            proc = subprocess.Popen(list(ctx["wine"]) + [str(acdir / "acs.exe")], cwd=str(acdir), env=env, stdout=fh,
                                    stderr=subprocess.STDOUT, start_new_session=True)
        notify("Abriendo Assetto Corsa: %s en %s" % (
            next(c["name"] for c in content["cars"] if c["id"] == o["car"]),
            next(t["name"] for t in content["tracks"] if t["id"] == o["track"] and t["layout"] == o["layout"])))
        t0 = time.time()
        while time.time() - t0 < 120 and proc.poll() is None:
            if pgrep(r"acs\.exe"):
                started = True
                break
            time.sleep(1)
        if started:
            t_game = time.time()
            ok("Assetto Corsa en ejecución.")
            if cfg.get("session_monitor", True):
                monitor = SessionMonitor(session_log_path())
                monitor.start()
            while proc.poll() is None or pgrep(r"acs\.exe"):
                new_dbg = set(crash_dialog_pids()) - dbg_before
                if new_dbg:
                    if game_hung(needles):
                        crashed = True
                        kill_crashed(needles)
                        break
                    dbg_before |= new_dbg
                time.sleep(3)
            ok("Assetto Corsa cerrado.")
    finally:
        if monitor:
            monitor.stop()
            monitor.join(3)
        if caf and caf.poll() is None:
            caf.terminate()
        if game_mode:
            set_game_mode("auto")
        played = time.time() - t_game if started else 0.0
        try:     # el registro del juego, para diagnosticar sin Terminal (también va en el informe)
            src = ac_docs_cfg(ctx).parent / "logs" / "log.txt"
            if src.exists():
                (NEO_LOGS / "assetto_corsa_juego.txt").write_text(_tail_text(src, 400_000), encoding="utf-8")
        except OSError:
            pass
        finish_session(cfg, gkey, "Assetto Corsa", started, played, crashed)
    return 0


# =====================================================================================
#  Para todos: primer inicio en cualquier Mac (motor, D3DMetal, botella, Steam) y paquete
#  para compartir (app + motor SIN los archivos de Apple + código fuente + instrucciones).
# =====================================================================================
STEAM_SETUP_URLS = ["https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe",
                    "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe"]
GPTK_PAGE = "https://developer.apple.com/download/all/?q=game%20porting%20toolkit"
MOTOR_ARCHIVE = "NeoEngine-motor.tar.xz"
SHARE_DIR_NAME = "Neo Launcher para compartir"
MIN_MACOS = (15, 4)                    # macOS mínimo del paquete: el mismo que pide D3DMetal 3.0
DIST_ROOT = NEO_ROOT / "dist"          # motor compilado aparte para repartir (neo_engine.sh dist)
GITHUB_DIR = NEO_ROOT / "github"       # README, guías de instalación, LICENSE y build.sh del repositorio
GITHUB_FILES = ("README.md", "README.es.md", "INSTALL.md", "INSTALACION.md", "LICENSE", "build.sh")
REPO_DIR_NAME = "Repositorio para GitHub"
STEAM_BOTTLE = NEO_BOTTLES / "cs2"          # botella de Steam (el nombre viene de cuando era solo para CS2)
DEV_TOOLS = ["widl", "winebuild", "winecpp", "winedump", "wineg++", "winegcc", "wmc", "wrc", "function_grep.pl"]


def engine_root() -> Optional[Path]:
    w = neo_engine_wine()
    return Path(w).resolve().parent.parent if w else None


def d3dmetal_version() -> str:
    e = engine_root()
    try:
        return (e / "D3DMETAL_VERSION").read_text().strip() if e else ""
    except OSError:
        return ""


def steam_logged_in(steam_dir: Optional[Path]) -> bool:
    try:
        return bool(steam_dir) and '"AccountName"' in (steam_dir / "config" / "loginusers.vdf").read_text(
            encoding="utf-8", errors="replace")
    except OSError:
        return False


def steam_user_name(steam_dir: Optional[Path]) -> str:
    """Nombre visible de la cuenta con la que se entró a Steam por última vez (config/loginusers.vdf)."""
    if not steam_dir:
        return ""
    try:
        d = parse_vdf((steam_dir / "config" / "loginusers.vdf").read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return ""
    users = next((v for k, v in d.items() if k.lower() == "users" and isinstance(v, dict)), {})
    first = ""
    for u in users.values():
        if not isinstance(u, dict):
            continue
        name = str(u.get("PersonaName") or u.get("AccountName") or "").strip()
        if str(u.get("MostRecent", "0")) == "1" and name:
            return name
        first = first or name
    return first


# ---------- joysticks (desde la 2.2) ----------
def winebus_has_sdl(so: Path) -> bool:
    """winebus.so compilado con SDL2 nombra la biblioteca que abre: así se sabe si reconoce joysticks."""
    try:
        return b"libSDL2-2.0.0.dylib" in so.read_bytes()
    except OSError:
        return False


def engine_has_sdl(eng: Optional[Path] = None) -> bool:
    eng = eng or engine_root()
    return bool(eng) and winebus_has_sdl(eng / "lib" / "wine" / "x86_64-unix" / "winebus.so")


def bundled_motor_archive() -> Optional[Path]:
    """El motor que viene adentro de la app instalada (para actualizar piezas sueltas)."""
    for app in (Path("/Applications/Neo Launcher.app"), HOME / "Applications" / "Neo Launcher.app"):
        p = app / "Contents" / "Resources" / "motor" / MOTOR_ARCHIVE
        if p.is_file():
            return p
    return None


def update_engine_joysticks() -> int:
    """Quien instala la 2.2 encima de una versión anterior conserva su motor (con sus botellas y D3DMetal):
    acá se cambian solo las dos piezas de los joysticks, sacándolas del motor que trae la app."""
    j = _JobLog("setup-joystick", "Soporte de joysticks", NEO_LOGS / "setup_joystick.log")
    eng = engine_root()
    if not eng:
        return j.done(1, "Falta el motor.")
    if engine_has_sdl(eng):
        return j.done(0, "El motor ya reconoce joysticks.")
    arc = bundled_motor_archive()
    if not arc:
        return j.done(1, "No encuentro el motor que viene con la app para sumar los joysticks.")
    tmp = NEO_ROOT / "entrada" / "motor-joystick"
    shutil.rmtree(str(tmp), ignore_errors=True)
    tmp.mkdir(parents=True, exist_ok=True)
    so_rel = "engine/%s/lib/wine/x86_64-unix/winebus.so" % eng.name
    sdl_rel = "deps/lib/libSDL2-2.0.0.dylib"
    j.say("Sumando al motor el soporte de joysticks (1 o 2 minutos)…")
    rc, out, err = run(["/usr/bin/tar", "-xJf", str(arc), "-C", str(tmp), so_rel, sdl_rel], timeout=1800)
    j.raw(out + err)
    new_so, new_sdl = tmp / so_rel, tmp / sdl_rel
    if rc != 0 or not winebus_has_sdl(new_so) or not new_sdl.is_file():
        shutil.rmtree(str(tmp), ignore_errors=True)
        return j.done(1, "El motor de la app no trae los joysticks o no coincide con el tuyo (%s)." % eng.name)
    deps = NEO_ROOT / "deps" / "lib"
    deps.mkdir(parents=True, exist_ok=True)
    backup = NEO_ROOT / "respaldos"
    backup.mkdir(exist_ok=True)
    dst_so = eng / "lib" / "wine" / "x86_64-unix" / "winebus.so"
    try:
        if dst_so.exists():
            shutil.copy2(str(dst_so), str(backup / "winebus.so.antes-joystick"))
        # Se reemplaza con rename: lo que ya está abierto (Steam) sigue con la pieza vieja hasta reiniciarlo.
        shutil.copy2(str(new_sdl), str(deps / (new_sdl.name + ".nuevo")))
        os.replace(str(deps / (new_sdl.name + ".nuevo")), str(deps / new_sdl.name))
        link = deps / "libSDL2.dylib"
        if not link.exists() and not link.is_symlink():
            os.symlink(new_sdl.name, str(link))
        shutil.copy2(str(new_so), str(dst_so.with_name("winebus.so.nuevo")))
        os.replace(str(dst_so.with_name("winebus.so.nuevo")), str(dst_so))
    except OSError as e:
        shutil.rmtree(str(tmp), ignore_errors=True)
        return j.done(1, "No pude copiar las piezas de los joysticks: %s" % e)
    for f in (dst_so, deps / new_sdl.name):
        run(["/usr/bin/xattr", "-d", "com.apple.quarantine", str(f)], timeout=60)
    relocate_dep_paths(eng, deps)
    shutil.rmtree(str(tmp), ignore_errors=True)
    if not engine_has_sdl(eng):
        return j.done(1, "No quedó el soporte de joysticks en el motor.")
    return j.done(0, "Listo: el motor reconoce joysticks. Si Steam estaba abierto, cerralo y abrilo de nuevo.")


def maybe_update_engine_joysticks(eng: Optional[Path]) -> None:
    """Lanza la actualización de joysticks una sola vez, en segundo plano, si hace falta y se puede."""
    if not eng or job_running("setup-motor") or job_running("setup-joystick") or job_path("setup-joystick").exists():
        return
    if engine_has_sdl(eng):
        return
    if not bundled_motor_archive():
        return
    try:
        subprocess.Popen([sys.executable or "/usr/bin/python3", str(Path(__file__).resolve()), "--update-joystick"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        pass


def api_setup(cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Qué falta para jugar en esta Mac. La app muestra el asistente de primer inicio con esto."""
    eng = engine_root()
    maybe_update_engine_joysticks(eng)
    ctx = resolve_context(cfg) if eng else {"errors": ["sin motor"]}
    steam_dir = ctx.get("steam_dir")
    jobs = [j for j in jobs_all() if str(j.get("key", "")).startswith("setup-")]
    d3d = d3dmetal_version()
    return {"engine": bool(eng), "engine_name": eng.name if eng else "", "d3dmetal": d3d,
            "bottle": is_bottle(STEAM_BOTTLE) or bool(ctx.get("bottle")), "steam": not ctx["errors"],
            "steam_logged": steam_logged_in(steam_dir), "steam_user": steam_user_name(steam_dir),
            "free_gb": round(free_gb(), 1),
            "has_source": (NEO_ROOT / "src").is_dir(), "gptk_page": GPTK_PAGE,
            "ready": bool(eng) and bool(d3d) and not ctx["errors"], "jobs": jobs}


def engine_script_env() -> Dict[str, str]:
    """neo_engine.sh usa python3: que sea el mismo de Neo Launcher (en una Mac sin herramientas de
    desarrollo, /usr/bin/python3 solo abre el cartel para instalarlas)."""
    py_dir = str(Path(sys.executable or "/usr/bin/python3").parent)
    return dict(os.environ, NEO_YES="1", NEO_ROOT=str(NEO_ROOT),
                PATH=py_dir + ":/usr/bin:/bin:/usr/sbin:/sbin:" + os.environ.get("PATH", ""))


class _JobLog:
    """Registro de una tarea del asistente: «» = mensaje para mostrar en la app."""

    def __init__(self, key: str, title_: str, log: Path) -> None:
        NEO_LOGS.mkdir(parents=True, exist_ok=True)
        self.key = key
        job_start(key, "setup", title_, log)
        self.fh = open(str(log), "w", encoding="utf-8")

    def say(self, msg: str) -> None:
        self.fh.write("» %s\n" % msg)
        self.fh.flush()

    def raw(self, text: str) -> None:
        self.fh.write(text[-6000:] + "\n")
        self.fh.flush()

    def done(self, rc: int, msg: str = "") -> int:
        self.say(msg or ("Listo." if rc == 0 else "Falló."))
        job_finish(self.key, rc, "" if rc == 0 else msg)
        self.fh.close()
        if msg:
            notify(msg, "Neo Launcher")
        return rc


_DEP_PATH_RE = re.compile(rb"/Users/[^/\x00]{1,64}/NeoEngine/deps/lib/([A-Za-z0-9._+-]+\.dylib)\x00")


def relocate_dep_paths(eng: Path, deps_lib: Path) -> List[str]:
    """El motor abre FreeType, GnuTLS y Vulkan por la ruta completa de la Mac donde se compiló
    (/Users/<quien lo compiló>/NeoEngine/deps/lib/…). En otra Mac esa ruta no existe y Wine se queda
    sin letras ni conexiones seguras. Se cambia por una ruta relativa al propio archivo
    (@loader_path/…), más corta y rellenada con ceros, así sirve para cualquier usuario y carpeta.
    Devuelve los archivos cambiados."""
    changed: List[str] = []
    for dirpath, _dirs, files in os.walk(str(eng)):
        rel = os.path.relpath(str(deps_lib), dirpath)
        for fn in files:
            p = Path(dirpath) / fn
            if p.is_symlink() or not p.is_file():
                continue
            try:
                data = p.read_bytes()
            except OSError:
                continue
            if b"/NeoEngine/deps/lib/" not in data:
                continue

            def sub(m: "re.Match[bytes]", rel: str = rel) -> bytes:
                new = ("@loader_path/%s/%s" % (rel, m.group(1).decode())).encode()
                old = m.group(0)                                   # termina en \0
                return old if len(new) + 1 > len(old) else new + b"\x00" * (len(old) - len(new))

            new_data = _DEP_PATH_RE.sub(sub, data)
            if new_data == data:
                continue
            tmp = p.with_name(p.name + ".neo-tmp")
            try:
                tmp.write_bytes(new_data)
                os.chmod(str(tmp), p.stat().st_mode & 0o7777)
                os.replace(str(tmp), str(p))
            except OSError:
                continue
            if _macho_signed(data) and is_macos():
                run(["/usr/bin/codesign", "--force", "--sign", "-", str(p)], timeout=60)
            changed.append(str(p))
    return changed


def _drop_staged(p: Path) -> None:
    """Borra la copia que hizo la app en NeoEngine/entrada (el original queda donde estaba)."""
    try:
        if p.resolve().parent == (NEO_ROOT / "entrada").resolve():
            p.unlink()
    except OSError:
        pass


def rosetta_ready() -> bool:
    """El motor es x86_64: en Apple Silicon necesita Rosetta 2, que macOS no trae instalado de fábrica."""
    if not is_macos() or os.uname().machine != "arm64":
        return True
    rc, _out, _err = run(["/usr/bin/arch", "-x86_64", "/usr/bin/true"], timeout=30)
    return rc == 0


ROSETTA_MISSING = ("Falta Rosetta 2 de Apple, que hace falta para los juegos de Windows. Tocá el botón de nuevo "
                   "y escribí tu contraseña cuando macOS la pida.")


def ensure_rosetta(say: Any) -> bool:
    """Instala Rosetta 2 si falta: macOS muestra su ventana para pedir la contraseña (sin Terminal)."""
    if rosetta_ready():
        return True
    say("Instalando Rosetta 2 de Apple (macOS te va a pedir tu contraseña)…")
    script = ('do shell script "/usr/sbin/softwareupdate --install-rosetta --agree-to-license" '
              'with prompt "Neo Launcher necesita instalar Rosetta 2 de Apple para abrir juegos de Windows." '
              'with administrator privileges')
    run(["/usr/bin/osascript", "-e", script], timeout=1800)
    return rosetta_ready()


def setup_motor(archive: Path) -> int:
    """Instala el motor desde NeoEngine-motor.tar.xz (viene adentro de la app o lo elegís vos)."""
    j = _JobLog("setup-motor", "Motor de juegos", NEO_LOGS / "setup_motor.log")
    if not ensure_rosetta(j.say):
        return j.done(1, ROSETTA_MISSING)
    if not archive.is_file():
        return j.done(1, "No encuentro el archivo del motor: %s" % archive)
    need = archive.stat().st_size * 4 / 1e9 + 1
    if free_gb() < need:
        return j.done(1, "Falta espacio: el motor necesita unos %.0f GB libres." % need)
    j.say("Instalando el motor (2 a 5 minutos)…")
    NEO_ROOT.mkdir(parents=True, exist_ok=True)
    rc, out, err = run(["/usr/bin/tar", "-xJf", str(archive), "-C", str(NEO_ROOT)], timeout=3600)
    j.raw(out + err)
    if rc != 0:
        return j.done(1, "No pude descomprimir el motor (código %d)." % rc)
    for sub in ("engine", "deps"):
        if (NEO_ROOT / sub).exists():
            run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", str(NEO_ROOT / sub)], timeout=600)
    if not neo_engine_wine():
        return j.done(1, "El archivo no tenía un motor válido.")
    eng = engine_root()
    if eng:
        fixed = relocate_dep_paths(eng, NEO_ROOT / "deps" / "lib")
        if fixed:
            j.raw("Rutas de FreeType/GnuTLS/Vulkan relativas en %d archivos.\n" % len(fixed))
    _drop_staged(archive)
    return j.done(0, "Motor instalado.")


def setup_gptk(dmg: Path) -> int:
    """D3DMetal es de Apple: cada usuario lo baja de developer.apple.com y acá se instala en el motor."""
    j = _JobLog("setup-gptk", "D3DMetal (de Apple)", NEO_LOGS / "setup_d3dmetal.log")
    script = NEO_ROOT / "neo_engine.sh"
    if not engine_root():
        return j.done(1, "Primero hay que instalar el motor.")
    if not script.exists():
        return j.done(1, "Falta neo_engine.sh en NeoEngine (abrí Neo Launcher de nuevo).")
    if not dmg.exists():
        return j.done(1, "No encuentro %s" % dmg)
    j.say("Instalando D3DMetal desde %s…" % dmg.name)
    env = engine_script_env()
    rc, out, err = run(["/bin/bash", str(script), "gptk", str(dmg)], timeout=1800, env=env)
    j.raw(out + err)
    if rc != 0 or not d3dmetal_version():
        if re.search(r"(?i)not permitted|no permitida", out + err):
            return j.done(1, "macOS no dejó abrir el archivo de Apple. Elegilo de nuevo desde Neo Launcher "
                             "(se copia solo a un lugar que se puede leer).")
        m = re.search(r"✗ ([^\n]+)", out + err)
        if m and "redist/lib/external" not in m.group(1):
            return j.done(1, m.group(1).strip())
        return j.done(1, "No pude instalar D3DMetal. ¿Es el archivo «Game Porting Toolkit» de Apple? "
                         "Detalle en NeoEngine/logs/setup_d3dmetal.log")
    _drop_staged(dmg)
    return j.done(0, "D3DMetal %s instalado." % d3dmetal_version())


def setup_steam(cfg: Dict[str, Any], name: str = "cs2", open_after: bool = True) -> int:
    """Crea la botella (Windows 10) e instala Steam adentro, sin ventanas del instalador."""
    j = _JobLog("setup-steam", "Steam para Windows", NEO_LOGS / "setup_steam.log")
    script = NEO_ROOT / "neo_engine.sh"
    bottle = NEO_BOTTLES / name
    if not engine_root():
        return j.done(1, "Primero hay que instalar el motor.")
    if not ensure_rosetta(j.say):
        return j.done(1, ROSETTA_MISSING)
    if WINE_UNSAFE_HOME and _wine_unsafe(str(NEO_ROOT)):
        return j.done(1, "Tu carpeta de usuario termina en punto o espacio y Wine no la puede usar, y no pude "
                         "mover NeoEngine a /Users/Shared. Escribinos a neoengine.launcher@gmail.com.")
    set_aside_broken_bottle(bottle, j.say)
    if not is_bottle(bottle):
        j.say("Creando la botella de Windows (1 o 2 minutos)…")
        rc, out, err = run(["/bin/bash", str(script), "bottle", name], timeout=1800,
                           env=engine_script_env())
        j.raw(out + err)
        if not is_bottle(bottle) or bottle_broken(bottle):
            return j.done(1, "No pude crear la botella. Detalle en NeoEngine/logs/setup_steam.log")
    c = dict(cfg, bottle_path=str(bottle))
    env = dict(os.environ, **build_env(c, "custom", bottle))
    wine = wine_base_cmd(c, "custom", bottle)
    if not wine:
        return j.done(1, "No encuentro el motor.")
    if not find_steam_dir(bottle):
        setup = DOWNLOAD_CACHE / "SteamSetup.exe"
        if not any(_download(u, setup, j.say) for u in STEAM_SETUP_URLS):
            return j.done(1, "No pude descargar Steam. Revisá internet y probá de nuevo.")
        j.say("Instalando Steam…")
        rc, out, err = run(wine + [to_win_path(setup), "/S"], timeout=1800, env=env)
        j.raw(out + err)
        run([str(Path(wine[0]).parent / "wineserver"), "-w"], timeout=600, env=env)
        if not find_steam_dir(bottle):
            try:
                setup.unlink()
            except OSError:
                pass
            return j.done(1, "El instalador de Steam terminó sin instalarlo (código %d). Probá de nuevo; si "
                             "sigue, mandá NeoEngine/logs/setup_steam.log a neoengine.launcher@gmail.com." % rc)
    if name == "cs2" and cfg.get("bottle_path") != str(bottle):
        try:
            cur = load_config()
            cur["bottle_path"] = str(bottle)
            save_config(cur)
        except OSError:
            pass
    steam_dir = find_steam_dir(bottle)
    if steam_dir and steam_client_ready(steam_dir) and not pgrep(r"steamwebhelper\.exe"):
        run([str(Path(wine[0]).parent / "wineserver"), "-k"], timeout=60, env=env)   # por si quedó colgado
    if steam_dir and not steam_client_ready(steam_dir):
        record_steam_env(env)
        running = steam_bootstrap(wine, env, steam_dir, j.say, j.fh)
        if not steam_client_ready(steam_dir):
            return j.done(1, "Steam no terminó de actualizarse. Revisá internet y tocá «Instalar Steam» de nuevo.")
        if running is not None:
            return j.done(0, "Steam listo. Iniciá sesión en la ventana de Steam.")
    rc = j.done(0, "Steam listo. Iniciá sesión en la ventana de Steam.")
    if open_after:
        open_steam(c)
    return rc


def steam_client_ready(steam_dir: Path) -> bool:
    """Steam recién instalado es solo el arranque: el cliente se baja la primera vez que se abre."""
    return ((steam_dir / "SteamUI.dll").exists() or (steam_dir / "steamui.dll").exists()) and \
        any((steam_dir / "bin" / "cef" / d).is_dir() for d in ("cef.win64", "cef.win7x64"))


def steam_bootstrap(wine: List[str], env: Dict[str, str], steam_dir: Path, say: Any, log: Any,
                    total: float = 1800) -> Optional[subprocess.Popen]:
    """Primera vez: Steam se baja a sí mismo (32 y después 64 bits) y se cierra para reiniciarse;
    acá se lo vuelve a abrir hasta que el cliente está completo. Devuelve el Steam que quedó abierto."""
    say("Steam se está descargando a sí mismo (unos 400 MB, varios minutos según tu internet)…")
    t_end = time.time() + total
    proc: Optional[subprocess.Popen] = None
    for _ in range(6):
        if time.time() > t_end:
            break
        proc = subprocess.Popen(wine + [str(steam_dir / "steam.exe"), "-cef-disable-gpu",
                                        "-cef-disable-gpu-compositing", "-no-dwrite"],
                                env=env, cwd=str(steam_dir), stdout=log, stderr=subprocess.STDOUT,
                                start_new_session=True)
        ready_since = 0.0
        while proc.poll() is None and time.time() < t_end:
            time.sleep(5)
            if not steam_client_ready(steam_dir):
                continue
            ready_since = ready_since or time.time()
            if pgrep(r"steamwebhelper\.exe") and time.time() - ready_since > 20:
                return proc             # actualizado y abierto: muestra la ventana para iniciar sesión
            if time.time() - ready_since > 75:
                # El reinicio después de actualizarse se cuelga con Wine (le pasa a todos):
                # el cliente ya está completo, así que se cierra y se abre normal.
                run([str(Path(wine[0]).parent / "wineserver"), "-k"], timeout=60, env=env)
                time.sleep(3)
                return None
        if proc.poll() is None:
            return proc
        if steam_client_ready(steam_dir):
            run([str(Path(wine[0]).parent / "wineserver"), "-k"], timeout=60, env=env)
            return None
        say("Steam se reinició para terminar de actualizarse…")
        time.sleep(3)
    return proc if proc and proc.poll() is None else None


def remove_test_bottle(name: str) -> int:
    """Borra una botella de prueba (nunca la de Steam ni la de Epic)."""
    if name in ("cs2", "epic") or not re.match(r"^[A-Za-z0-9._-]+$", name):
        bad("No se puede borrar esa botella.")
        return 1
    b = NEO_BOTTLES / name
    eng = engine_root()
    if b.is_dir():
        if eng:
            run([str(eng / "bin" / "wineserver"), "-k"], timeout=60, env=dict(os.environ, WINEPREFIX=str(b)))
        shutil.rmtree(str(b), ignore_errors=True)
    ok("Botella %s borrada." % name)
    return 0


# ---- Paquete para compartir ----
SHARE_README = """Neo Launcher %(ver)s · juegos de Windows en tu Mac con Apple Silicon
=====================================================================

Qué necesitás
  • Una Mac con Apple Silicon (M1 o más nueva, o MacBook Neo) y macOS 15.4 (Sequoia) o más nuevo.
  • Unos 10 GB libres para el motor y Steam (más lo que ocupen tus juegos).
  • Una cuenta gratis de Apple (Apple ID) para bajar D3DMetal de la página de Apple.

Cómo se instala
  1. Abrí «NeoLauncher.dmg» y arrastrá «Neo Launcher» a la carpeta «Aplicaciones» que aparece al lado.
  2. La primera vez macOS va a decir que no puede verificar la app (no está firmada por Apple).
     Andá a Ajustes del Sistema › Privacidad y seguridad, bajá hasta el final y tocá «Abrir igual».
  3. Neo Launcher abre un asistente que, sin usar Terminal:
       • prepara Python si tu Mac no lo tiene,
       • instala Rosetta 2 de Apple si falta (macOS te pide tu contraseña),
       • instala el motor (viene adentro de la app),
       • te lleva a la página de Apple para bajar «Game Porting Toolkit» (D3DMetal) y lo instala,
       • crea la botella de Windows e instala Steam.
  4. Iniciá sesión en Steam y listo: los juegos que andan aparecen en la Biblioteca.

Importante
  • D3DMetal es de Apple y su licencia no permite repartirlo: por eso lo baja cada uno.
  • Los juegos con anti-cheat de núcleo (Valorant, Fortnite, etc.) no andan con ningún motor
    de Wine. Neo Launcher los oculta o los ofrece en la nube.
  • Si algo falla: Ajustes › Ayuda › «Crear informe» guarda un .zip con los registros (sin
    contraseñas) para mandarlo a neoengine.launcher@gmail.com.

¿Te sirvió? Neo Launcher es gratis. Si querés apoyarlo, invitame un cafecito:
  https://cafecito.app/neo-engine
Página web: https://44pj95ptcs-stack.github.io/neo-launcher/
"""

SHARE_README_EN = """Neo Launcher %(ver)s · Windows games on your Apple Silicon Mac
==============================================================

What you need
  • A Mac with Apple Silicon (M1 or newer, or MacBook Neo) and macOS 15.4 (Sequoia) or newer.
  • About 10 GB free for the engine and Steam (plus the space your games take).
  • A free Apple account (Apple ID) to download D3DMetal from Apple's website.

How to install
  1. Open "NeoLauncher.dmg" and drag "Neo Launcher" to the "Aplicaciones" (Applications) folder next to it.
  2. The first time, macOS will say it can't verify the app (it isn't signed by Apple).
     Go to System Settings › Privacy & Security, scroll to the bottom and click "Open Anyway".
  3. Neo Launcher opens a setup wizard that, without the Terminal:
       • prepares Python if your Mac doesn't have it,
       • installs Apple's Rosetta 2 if it's missing (macOS asks for your password),
       • installs the engine (it comes inside the app),
       • takes you to Apple's page to download "Game Porting Toolkit" (D3DMetal) and installs it,
       • creates the Windows bottle and installs Steam.
  4. Sign in to Steam and you're done: the games that work show up in the Library.

Good to know
  • The app's interface is in Spanish for now.
  • D3DMetal belongs to Apple and its license doesn't allow redistributing it, so each user downloads it.
  • Games with kernel-level anti-cheat (Valorant, Fortnite, etc.) don't run on any Wine engine.
    Neo Launcher hides them or offers them in the cloud.
  • If something fails: Ajustes › Ayuda › "Crear informe" (Settings › Help › Create report) saves a .zip
    with the logs (no passwords) to email to neoengine.launcher@gmail.com.

Did it help? Neo Launcher is free. If you'd like to support it, buy me a coffee:
  https://cafecito.app/neo-engine
Website: https://44pj95ptcs-stack.github.io/neo-launcher/
"""

SHARE_PUBLISH = """Cómo publicar Neo Launcher %(ver)s (para vos)
=========================================

En esta carpeta quedó todo listo:
  • NeoLauncher.dmg ............. el instalador: la app con el motor adentro (sin los archivos de Apple). %(size)s
  • NeoLauncher-codigo-fuente.zip ... el código de la app, del motor y las modificaciones a Wine.
  • LEEME.txt y README (English).txt ... instrucciones para quien la instala.
  • Repositorio para GitHub ..... los archivos del repositorio: código, README en inglés y en español,
                                  guías de instalación (INSTALL.md / INSTALACION.md) y licencia.

Publicarla en GitHub (gratis, sin Terminal)
  1. Entrá a github.com y tocá «New repository» (por ejemplo «neo-launcher», público). Si querés
     postular el proyecto a programas para open source, usá tu cuenta de siempre: algunos piden
     que tenga más de 2 años.
  2. En el repositorio: «Add file › Upload files» y arrastrá TODOS los archivos de la carpeta
     «Repositorio para GitHub» (los archivos, no la carpeta). Tocá «Commit changes».
  3. Tocá «Releases › Create a new release», poné de versión «v%(ver)s» y arrastrá «NeoLauncher.dmg»
     y «NeoLauncher-codigo-fuente.zip» a la zona de archivos. GitHub acepta archivos de hasta 2 GB.
  4. Compartí el link de la versión.

Legal (lo que hay que respetar)
  • Wine es LGPL: el código fuente con tus modificaciones tiene que estar disponible junto a la
    app. Por eso va «NeoLauncher-codigo-fuente.zip»: subilo siempre con cada versión.
  • D3DMetal (Game Porting Toolkit) es de Apple: el paquete NO lo incluye y cada usuario lo baja.
    Su licencia es para evaluar y desarrollar, así que la app tiene que ser gratis.
  • No uses nombres ni logos de CrossOver, Steam o Epic como si fueran tuyos.

Opcional: firmar la app
  Sin firma, cada usuario tiene que tocar «Abrir igual» la primera vez. Para que abra directo
  hace falta la membresía del Apple Developer Program (paga, anual) para firmar y notarizar.
"""

SOURCE_README = """Código fuente de Neo Launcher %(ver)s
==============================

  • neo_engine.sh ......... compila el motor: baja el código de Wine que publica CodeWeavers
                            (núcleo LGPL de CrossOver %(cx)s), las bibliotecas que usa (con su sha256)
                            y aplica todas las modificaciones de Neo Engine (están en este script).
  • cs2_launcher.py ....... el motor del launcher (Python).
  • NeoLauncher.swift ..... la app (SwiftUI).
  • stub_epic.c ........... ayudante para GTA V (Epic).
  • neo-launcher .......... el arranque de la app.

Wine se distribuye bajo la licencia LGPL 2.1 o posterior. El código original está en
https://www.codeweavers.com/crossover/source (versión %(cx)s).
"""


def _human_size(p: Path) -> str:
    try:
        return "(%.0f MB)" % (p.stat().st_size / 1e6)
    except OSError:
        return ""


def _is_macho(p: Path) -> bool:
    try:
        with open(str(p), "rb") as fh:
            m = fh.read(4)
    except OSError:
        return False
    return m in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe")


def _macho_minos(p: Path) -> Optional[Tuple[int, int]]:
    """macOS mínimo que pide un Mach-O (el mayor entre sus arquitecturas); None si no lo dice."""
    best: Optional[Tuple[int, int]] = None
    try:
        with open(str(p), "rb") as fh:
            magic = fh.read(4)
            offs: List[int] = []
            if magic == b"\xca\xfe\xba\xbe":                      # universal
                n = struct.unpack(">I", fh.read(4))[0]
                for _ in range(min(n, 8)):
                    offs.append(struct.unpack(">5I", fh.read(20))[2])
            elif magic in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf"):
                offs.append(0)
            for off in offs:
                fh.seek(off)
                hdr = fh.read(32)
                end = "<" if hdr[:4] == b"\xcf\xfa\xed\xfe" else ">" if hdr[:4] == b"\xfe\xed\xfa\xcf" else ""
                if not end:
                    continue
                ncmds, sizeofcmds = struct.unpack_from(end + "II", hdr, 16)
                cmds = fh.read(min(sizeofcmds, 1 << 20))
                pos = 0
                for _ in range(ncmds):
                    if pos + 8 > len(cmds):
                        break
                    cmd, size = struct.unpack_from(end + "II", cmds, pos)
                    v = None
                    if cmd == 0x32 and pos + 16 <= len(cmds):        # LC_BUILD_VERSION: plataforma, minos…
                        v = struct.unpack_from(end + "I", cmds, pos + 12)[0]
                    elif cmd == 0x24 and pos + 12 <= len(cmds):      # LC_VERSION_MIN_MACOSX
                        v = struct.unpack_from(end + "I", cmds, pos + 8)[0]
                    if v is not None:
                        mv = (v >> 16, (v >> 8) & 0xFF)
                        if best is None or mv > best:
                            best = mv
                    pos += max(size, 8)
    except (OSError, struct.error):
        return None
    return best


def macho_too_new(root: Path, limit: Tuple[int, int] = MIN_MACOS) -> List[str]:
    """Programas de Mac dentro de root que no abrirían en un macOS anterior a limit."""
    bad: List[str] = []
    for d, _dirs, files in os.walk(str(root)):
        for f in files:
            p = Path(d) / f
            if p.is_symlink() or not p.is_file():
                continue
            v = _macho_minos(p)
            if v and v > limit:
                bad.append("%s (macOS %d.%d)" % (p.relative_to(root), v[0], v[1]))
    return sorted(bad)


def _macho_weak_system_imports(p: Path) -> Set[str]:
    """Funciones de macOS que un Mach-O importa como «débiles» (LC_DYLD_CHAINED_FIXUPS). Una función
    del sistema queda débil cuando es más nueva que el macOS mínimo del programa: en un macOS anterior
    vale NULL y llamarla cierra el programa (SIGSEGV)."""
    out: Set[str] = set()
    try:
        d = p.read_bytes()
        if d[:4] != b"\xcf\xfa\xed\xfe":
            return out
        ncmds = struct.unpack_from("<I", d, 16)[0]
        pos, dylibs, cf = 32, [], None
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", d, pos)
            if cmd in (0xC, 0x80000018, 0x8000001F, 0x80000023):    # LOAD/WEAK/REEXPORT/UPWARD_DYLIB
                off = struct.unpack_from("<I", d, pos + 8)[0]
                dylibs.append(d[pos + off:pos + size].split(b"\0")[0].decode(errors="replace"))
            elif cmd == 0x80000034:                                  # LC_DYLD_CHAINED_FIXUPS
                cf = struct.unpack_from("<I", d, pos + 8)[0]
            pos += max(size, 8)
        if cf is None:
            return out
        _v, _s, imp, sym, cnt, fmt, _sf = struct.unpack_from("<IIIIIII", d, cf)
        for i in range(cnt):
            if fmt in (1, 2):
                v = struct.unpack_from("<I", d, cf + imp + (4 if fmt == 1 else 8) * i)[0]
                lib, weak, name_off = v & 0xFF, (v >> 8) & 1, v >> 9
            else:
                v = struct.unpack_from("<Q", d, cf + imp + 16 * i)[0]
                lib, weak, name_off = v & 0xFFFF, (v >> 16) & 1, v >> 32
            libname = dylibs[lib - 1] if 0 < lib <= len(dylibs) else ""
            if weak and libname.startswith(("/usr/lib/", "/System/")):
                out.add(d[cf + sym + name_off:].split(b"\0")[0].decode(errors="replace"))
    except (OSError, struct.error, IndexError):
        pass
    return out


def macho_newly_weak(eng: Path, ref: Path) -> List[str]:
    """Funciones de macOS que en eng son débiles y en ref (el motor de esta Mac) no: funciones más nuevas
    que el macOS mínimo, que en una Mac más vieja no existen."""
    bad: List[str] = []
    for d, _dirs, files in os.walk(str(eng)):
        for f in files:
            p = Path(d) / f
            if p.is_symlink() or not p.is_file() or not _is_macho(p):
                continue
            rel = p.relative_to(eng)
            extra = _macho_weak_system_imports(p) - _macho_weak_system_imports(ref / rel)
            bad += ["%s: %s" % (rel, s.lstrip("_")) for s in sorted(extra)]
    return bad


def _manifest_built(e: Path) -> str:
    try:
        return str(json.loads((e / "neo-engine.json").read_text(encoding="utf-8")).get("built", ""))
    except (OSError, ValueError):
        return ""


def _overlay_macho(src_eng: Path, dst_eng: Path) -> Tuple[int, List[str]]:
    """Cambia cada programa de Mac de dst_eng por el mismo de src_eng (el motor para repartir).
    Lo demás (DLL de Windows, arreglos, Mono, Gecko) queda como en el motor de esta Mac."""
    n = 0
    missing: List[str] = []
    for d, _dirs, files in os.walk(str(dst_eng)):
        for f in files:
            p = Path(d) / f
            if p.is_symlink() or not p.is_file() or not _is_macho(p):
                continue
            rel = p.relative_to(dst_eng)
            s = src_eng / rel
            if s.is_file() and not s.is_symlink() and _is_macho(s):
                tmp = p.with_name(p.name + ".neo-new")
                shutil.copy2(str(s), str(tmp))
                os.replace(str(tmp), str(p))
                n += 1
            else:
                missing.append(str(rel))
    return n, missing


_MACHO_THIN = {b"\xcf\xfa\xed\xfe": "<", b"\xfe\xed\xfa\xcf": ">"}


def _macho_signed(data: bytes) -> bool:
    """True si el Mach-O (simple o universal) trae firma, que habría que rehacer al tocarlo."""
    def thin(off: int) -> bool:
        end = _MACHO_THIN.get(data[off:off + 4])
        if not end:
            return False
        ncmds = struct.unpack_from(end + "I", data, off + 16)[0]
        pos = off + 32
        for _ in range(ncmds):
            cmd, size = struct.unpack_from(end + "II", data, pos)
            if cmd == 0x1D:                                   # LC_CODE_SIGNATURE
                return True
            pos += max(size, 8)
        return False
    try:
        if data[:4] == b"\xca\xfe\xba\xbe":                    # universal: se mira cada arquitectura
            n = struct.unpack_from(">I", data, 4)[0]
            return any(thin(struct.unpack_from(">I", data, 8 + 20 * i + 8)[0]) for i in range(min(n, 8)))
        return thin(0)
    except struct.error:
        return False


def scrub_user_name(root: Path, user: Optional[str] = None) -> Tuple[int, List[str]]:
    """Cambia «/Users/<usuario>/» por un nombre neutro del mismo largo en todos los archivos de root.

    Al compilar, el motor guarda las rutas de compilación (que llevan el usuario de esta Mac).
    En otra Mac esas rutas no existen y no se usan, así que cambiarlas no altera nada; el largo
    se mantiene para no mover nada dentro de los programas. Devuelve (archivos cambiados,
    programas firmados que hay que volver a firmar)."""
    user = user or HOME.name
    base = "neo-launcher-build"
    neutral = (base * (len(user) // len(base) + 1))[:len(user)]
    old, new = ("/Users/%s/" % user).encode(), ("/Users/%s/" % neutral).encode()
    if old == new:
        return 0, []
    changed, resign = 0, []
    for dirpath, _dirs, files in os.walk(str(root)):
        for fn in files:
            p = Path(dirpath) / fn
            if p.is_symlink() or not p.is_file():
                continue
            try:
                data = p.read_bytes()
            except OSError:
                continue
            if old not in data:
                continue
            tmp = p.with_name(p.name + ".neo-tmp")
            tmp.write_bytes(data.replace(old, new))
            os.chmod(str(tmp), p.stat().st_mode & 0o7777)
            os.replace(str(tmp), str(p))
            changed += 1
            if _macho_signed(data):
                resign.append(str(p))
    return changed, resign


def user_name_left(root: Path, user: Optional[str] = None) -> List[str]:
    old = ("/Users/%s/" % (user or HOME.name)).encode()
    left = []
    for dirpath, _dirs, files in os.walk(str(root)):
        for fn in files:
            p = Path(dirpath) / fn
            if p.is_symlink() or not p.is_file():
                continue
            try:
                if old in p.read_bytes():
                    left.append(str(p.relative_to(root)))
            except OSError:
                pass
    return left


def _scrub_and_check(j: "_JobLog", root: Path) -> bool:
    changed, resign = scrub_user_name(root)
    for i in range(0, len(resign), 100):
        rc, out, err = run(["/usr/bin/codesign", "--force", "--sign", "-"] + resign[i:i + 100], timeout=600)
        if rc != 0:
            j.raw(out + err)
            return False
    left = user_name_left(root)
    j.raw("Nombre de usuario quitado de %d archivos (%d refirmados); quedan %d.\n"
          % (changed, len(resign), len(left)) + "".join("  %s\n" % x for x in left[:20]))
    return not left


def package_for_sharing(cfg: Dict[str, Any], app: Path) -> int:
    """Arma en el Escritorio la carpeta «Neo Launcher para compartir»."""
    j = _JobLog("setup-paquete", "Paquete para compartir", NEO_LOGS / "paquete.log")
    # Que la Mac no se duerma mientras se arma: son varios pasos largos.
    try:
        subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass
    eng = engine_root()
    script = NEO_ROOT / "neo_engine.sh"
    if not eng or not script.exists():
        return j.done(1, "Falta el motor o neo_engine.sh.")
    if not (app / "Contents" / "Info.plist").exists():
        return j.done(1, "No encuentro la app en %s" % app)
    if free_gb() < 6:
        return j.done(1, "Hacen falta unos 6 GB libres para armar el paquete.")
    # 0) que el motor que se reparte tenga todos los arreglos (el de Epic se compila acá)
    if (NEO_ROOT / "src").is_dir() and not engine_has_epic_fix():
        j.say("Actualizando el motor con los últimos arreglos (unos minutos)…")
        rc, out, err = run(["/bin/bash", str(script), "fix"], timeout=5400,
                           env=engine_script_env())
        j.raw(out + err)
    # 0b) El motor de esta Mac pide el macOS con el que se compiló (por ejemplo 27.2): en una Mac con
    #     un macOS anterior no abriría. Para repartir se compila aparte uno que abre desde MIN_MACOS
    #     (dist/), sin tocar tu motor ni tus botellas; de ahí se toman los programas de Mac.
    min_txt = "%d.%d" % MIN_MACOS
    dist_eng: Optional[Path] = None
    if macho_too_new(eng):
        dist_eng = DIST_ROOT / eng.name
        if (not (dist_eng / "bin" / "wine").is_file() or macho_too_new(dist_eng)
                or _manifest_built(dist_eng) < _manifest_built(eng) or macho_newly_weak(dist_eng, eng)):
            if free_gb() < 12:
                return j.done(1, "Hacen falta unos 12 GB libres para compilar el motor para macOS %s." % min_txt)
            j.say("Compilando el motor para que abra desde macOS %s (45 a 120 minutos la primera vez)…" % min_txt)
            rc, out, err = run(["/bin/bash", str(script), "dist"], timeout=5 * 3600,
                               env=engine_script_env())
            j.raw(out + err)
            if rc != 0 or not (dist_eng / "bin" / "wine").is_file():
                return j.done(1, "No pude compilar el motor para macOS %s. El detalle quedó en "
                                 "NeoEngine/logs/build-dist-%s.log" % (min_txt, eng.name))
    stage = NEO_ROOT / "paquete"
    shutil.rmtree(str(stage), ignore_errors=True)
    (stage / "engine").mkdir(parents=True)
    # 1) copia del motor (en APFS es instantánea) y se le sacan los archivos de Apple
    j.say("Copiando el motor…")
    dst_eng = stage / "engine" / eng.name
    rc, out, err = run(["/bin/cp", "-cR", str(eng), str(dst_eng)], timeout=3600)
    if rc != 0:
        rc, out, err = run(["/bin/cp", "-R", str(eng), str(dst_eng)], timeout=3600)
    if rc != 0:
        return j.done(1, "No pude copiar el motor: %s" % (err or out)[-200:])
    j.say("Quitando D3DMetal y demás archivos de Apple de la copia…")
    cx = eng.name.replace("winecx-", "")
    rc, out, err = run(["/bin/bash", str(script), "gptk-remove"], timeout=1800,
                       env=dict(engine_script_env(), NEO_ROOT=str(stage), CX_VERSION=cx))
    j.raw(out + err)
    leftovers = [p for p in ("lib/external/D3DMetal.framework", "lib/external/libd3dshared.dylib",
                             "lib/.neo-pre-gptk", "D3DMETAL_VERSION") if (dst_eng / p).exists()]
    if rc != 0 or leftovers:
        return j.done(1, "No pude quitar los archivos de Apple de la copia (%s). No se armó el paquete."
                      % ", ".join(leftovers or ["gptk-remove"]))
    shutil.rmtree(str(dst_eng / "include"), ignore_errors=True)       # solo sirven para compilar
    # Enlaces vacíos hacia donde cada usuario instala D3DMetal (se vuelven a crear al instalarlo).
    unix_dir = dst_eng / "lib" / "wine" / "x86_64-unix"
    for p in sorted(unix_dir.iterdir()) if unix_dir.is_dir() else []:
        if p.is_symlink() and "external/" in os.readlink(str(p)):
            p.unlink()
    for t in DEV_TOOLS:
        try:
            (dst_eng / "bin" / t).unlink()
        except OSError:
            pass
    (stage / "deps" / "lib").mkdir(parents=True)
    for p in sorted((NEO_ROOT / "deps" / "lib").glob("*.dylib")):
        run(["/bin/cp", "-a", str(p), str(stage / "deps" / "lib" / p.name)], timeout=60)
    if dist_eng is not None:
        j.say("Poniendo los programas del motor que abren desde macOS %s…" % min_txt)
        n_mac, sin_par = _overlay_macho(dist_eng, dst_eng)
        j.raw("Programas de Mac cambiados: %d. Sin par en el motor para repartir: %s\n"
              % (n_mac, ", ".join(sin_par[:10]) or "ninguno"))
    too_new = macho_too_new(dst_eng) + macho_too_new(stage / "deps")
    # Funciones de macOS más nuevas que el mínimo quedan «débiles»: en una Mac anterior valen NULL y el
    # motor se cae (así pasó con pipe2, que existe recién desde macOS 27).
    weak = macho_newly_weak(dst_eng, eng)
    if weak:
        j.raw("Funciones de macOS que faltan antes de %s:\n%s\n" % (min_txt, "\n".join("  " + x for x in weak[:40])))
        return j.done(1, "El motor usaría funciones que no existen en macOS %s (%s). No se armó el paquete."
                      % (min_txt, ", ".join(weak[:3])))
    if too_new:
        j.raw("Piden un macOS más nuevo que %s:\n%s\n" % (min_txt, "\n".join("  " + x for x in too_new[:40])))
        return j.done(1, "El motor no abriría en macOS %s (%s). No se armó el paquete."
                      % (min_txt, ", ".join(too_new[:3])))
    j.raw("Todos los programas del motor abren desde macOS %s.\n" % min_txt)
    # Respaldos de arreglos anteriores: solo sirven en esta Mac para volver atrás.
    for d in (".neo-prev", ".neo-pre-fix"):
        shutil.rmtree(str(dst_eng / "lib" / d), ignore_errors=True)
    # Que no viaje nada de esta Mac: el nombre de usuario queda en las rutas de compilación.
    j.say("Quitando tu nombre de usuario de la copia…")
    if not _scrub_and_check(j, stage):
        return j.done(1, "No pude quitar tu nombre de usuario de la copia. No se armó el paquete.")
    # FreeType, GnuTLS y Vulkan se abren por ruta completa: que sea relativa, o en otra Mac no las encuentra.
    fixed = relocate_dep_paths(dst_eng, stage / "deps" / "lib")
    left = [str(p.relative_to(dst_eng)) for p in dst_eng.rglob("*.so")
            if p.is_file() and not p.is_symlink() and _DEP_PATH_RE.search(p.read_bytes())]
    j.raw("Rutas de librerías relativas en %d archivos; quedan %d absolutas.\n" % (len(fixed), len(left)))
    if left:
        return j.done(1, "El motor quedaría buscando librerías en esta Mac (%s). No se armó el paquete."
                      % ", ".join(left[:3]))
    # 2) motor comprimido
    j.say("Comprimiendo el motor (5 a 10 minutos)…")
    archive = stage / MOTOR_ARCHIVE
    rc, out, err = run(["/usr/bin/tar", "--options", "xz:compression-level=6,xz:threads=0", "-cJf",
                        str(archive), "-C", str(stage), "engine", "deps"], timeout=7200)
    if rc != 0:
        rc, out, err = run(["/usr/bin/tar", "-cJf", str(archive), "-C", str(stage), "engine", "deps"], timeout=7200)
    if rc != 0 or not archive.exists():
        return j.done(1, "No pude comprimir el motor: %s" % (err or out)[-200:])
    shutil.rmtree(str(stage / "engine"), ignore_errors=True)
    shutil.rmtree(str(stage / "deps"), ignore_errors=True)
    # 3) la app, con el motor y los scripts adentro
    j.say("Armando la app…")
    out_app = stage / "Neo Launcher.app"
    rc, out, err = run(["/usr/bin/ditto", str(app), str(out_app)], timeout=1800)
    if rc != 0:
        return j.done(1, "No pude copiar la app: %s" % (err or out)[-200:])
    macos = out_app / "Contents" / "MacOS"
    bins = sorted(macos.glob("NeoLauncherUI-*"), key=lambda p: p.stat().st_mtime)
    if not bins:
        return j.done(1, "La app no tiene la interfaz compilada. Abrí Neo Launcher una vez y probá de nuevo.")
    for p in list(macos.iterdir()):
        if p.name.startswith("NeoLauncherUI") and p != bins[-1]:
            p.unlink()
    res = out_app / "Contents" / "Resources" / "motor"
    res.mkdir(parents=True, exist_ok=True)
    for src in (Path(__file__).resolve(), script):
        shutil.copyfile(str(src), str(res / src.name))
    os.replace(str(archive), str(res / MOTOR_ARCHIVE))
    (res / "VERSION").write_text(VERSION, encoding="utf-8")
    if not _scrub_and_check(j, out_app):
        return j.done(1, "No pude quitar tu nombre de usuario de la app. No se armó el paquete.")
    run(["/usr/bin/plutil", "-replace", "CFBundleShortVersionString", "-string", VERSION,
         str(out_app / "Contents" / "Info.plist")], timeout=30)
    run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(out_app)], timeout=600)
    # 4) la carpeta para compartir: en el Escritorio si se puede escribir y borrar ahí. Las tareas en
    #    segundo plano no siempre tienen permiso de macOS para el Escritorio (igual que con Descargas):
    #    entonces el paquete queda en NeoEngine, en una carpeta con el mismo nombre.
    share = HOME / "Desktop" / SHARE_DIR_NAME
    try:
        share.mkdir(parents=True, exist_ok=True)
        probe = share / ".neo-prueba"
        probe.write_text("", encoding="utf-8")
        probe.unlink()
        if (share / "NeoLauncher.dmg").exists():
            (share / "NeoLauncher.dmg").unlink()       # si no se puede borrar, tampoco se puede reemplazar
    except OSError:
        share = NEO_ROOT / SHARE_DIR_NAME
        share.mkdir(parents=True, exist_ok=True)
    dmg_path = share / "NeoLauncher.dmg"           # sin espacios ni acentos: GitHub los cambia
    for legacy in ("Neo Launcher.zip", "Neo Launcher - código fuente.zip", "NeoLauncher.zip", "NeoLauncher.dmg"):
        try:
            (share / legacy).unlink()
        except OSError:
            pass
    # Instalador de Mac: la app y un acceso a Aplicaciones para arrastrarla, más las instrucciones.
    j.say("Armando el instalador (.dmg)…")
    dmg_root = stage / "instalador"
    dmg_root.mkdir()
    os.replace(str(out_app), str(dmg_root / "Neo Launcher.app"))
    os.symlink("/Applications", str(dmg_root / "Aplicaciones"))
    (dmg_root / "LEEME.txt").write_text(SHARE_README % {"ver": VERSION}, encoding="utf-8")
    (dmg_root / "README (English).txt").write_text(SHARE_README_EN % {"ver": VERSION}, encoding="utf-8")
    rc, out, err = run(["/usr/bin/hdiutil", "create", "-volname", "Neo Launcher %s" % VERSION, "-srcfolder",
                        str(dmg_root), "-ov", "-format", "UDZO", str(dmg_path)], timeout=3600)
    if rc != 0 or not dmg_path.exists():
        return j.done(1, "No pude armar el instalador: %s" % (err or out)[-200:])
    # 5) código fuente (LGPL) e instrucciones
    src_dir = stage / "NeoLauncher-codigo-fuente"
    src_dir.mkdir()
    for p in (Path(__file__).resolve(), script, NEO_ROOT / "launcher-app" / "NeoLauncher.swift",
              NEO_ROOT / "launcher-app" / "stub_epic.c", app / "Contents" / "MacOS" / "neo-launcher",
              app / "Contents" / "Info.plist", app / "Contents" / "Resources" / "AppIcon.icns",
              NEO_ROOT / "launcher-app" / "NeoLauncher-logo.svg"):
        if p.exists():
            shutil.copyfile(str(p), str(src_dir / p.name))
    for name in GITHUB_FILES:
        if (GITHUB_DIR / name).is_file():
            shutil.copyfile(str(GITHUB_DIR / name), str(src_dir / name))
    for name in ("neo-launcher", "build.sh", "neo_engine.sh"):
        if (src_dir / name).exists():
            os.chmod(str(src_dir / name), 0o755)
    (src_dir / "LEEME.txt").write_text(SOURCE_README % {"ver": VERSION, "cx": cx}, encoding="utf-8")
    if not _scrub_and_check(j, src_dir):
        return j.done(1, "No pude quitar tu nombre de usuario del código. No se armó el paquete.")
    src_zip = share / "NeoLauncher-codigo-fuente.zip"
    try:
        src_zip.unlink()
    except OSError:
        pass
    run(["/usr/bin/ditto", "-c", "-k", "--keepParent", str(src_dir), str(src_zip)], timeout=600)
    # Los mismos archivos sueltos, listos para arrastrar a GitHub («Add file › Upload files»).
    repo = share / REPO_DIR_NAME
    shutil.rmtree(str(repo), ignore_errors=True)
    shutil.copytree(str(src_dir), str(repo), ignore=shutil.ignore_patterns("LEEME.txt"))
    (share / "LEEME.txt").write_text(SHARE_README % {"ver": VERSION}, encoding="utf-8")
    (share / "README (English).txt").write_text(SHARE_README_EN % {"ver": VERSION}, encoding="utf-8")
    (share / "PUBLICAR (para vos).txt").write_text(
        SHARE_PUBLISH % {"ver": VERSION, "size": _human_size(dmg_path)}, encoding="utf-8")
    shutil.rmtree(str(stage), ignore_errors=True)
    where = "el Escritorio" if share.parent == HOME / "Desktop" else "la carpeta NeoEngine"
    return j.done(0, "Paquete listo en %s, carpeta «%s»." % (where, share.name))


def main() -> int:
    ap = argparse.ArgumentParser(description="%s v%s" % (APP_NAME, VERSION))
    ap.add_argument("--launch", action="store_true", help="lanzar directo con la config guardada")
    ap.add_argument("--diag", action="store_true", help="diagnóstico de botella, pila gráfica, energía y memoria")
    ap.add_argument("--dry-run", action="store_true", help="mostrar comando y variables sin ejecutar")
    ap.add_argument("--write-cfg", action="store_true", help="solo generar autoexec.cfg y cs2_video.txt")
    ap.add_argument("--hud", action="store_true", help="activar Metal HUD para este lanzamiento")
    ap.add_argument("--steam", action="store_true", help="abrir Steam visible (iniciar sesión / instalar CS2)")
    ap.add_argument("--gui", action="store_true", help="modo app (CS2.app): diálogos y notificaciones nativas")
    ap.add_argument("--json", choices=["library", "status", "settings", "last-session", "epic", "compat", "ac",
                                       "setup"],
                    help="datos para la interfaz, en JSON")
    ap.add_argument("--set", action="append", metavar="CLAVE=valor", help="cambia un ajuste (repetible)")
    ap.add_argument("--play", metavar="APPID", help="lanza un juego de Steam (730 = CS2 con su perfil)")
    ap.add_argument("--install", metavar="APPID", help="instala un juego con Steam (steam://install)")
    ap.add_argument("--uninstall", metavar="APPID", help="desinstala un juego con Steam")
    ap.add_argument("--store", metavar="APPID", help="abre la página del juego en la tienda de Steam (comprar/instalar)")
    ap.add_argument("--epic-setup", action="store_true", help="instala legendary (cliente de Epic) en NeoEngine")
    ap.add_argument("--epic-refresh", action="store_true", help="actualiza la lista de juegos de tu cuenta de Epic")
    ap.add_argument("--epic-login", metavar="CODIGO", help="inicia sesión en Epic con el código de autorización")
    ap.add_argument("--epic-logout", action="store_true", help="cierra la sesión de Epic")
    ap.add_argument("--epic-install", metavar="APP", help="descarga un juego de Epic (legendary)")
    ap.add_argument("--epic-uninstall", metavar="APP", help="desinstala un juego de Epic")
    ap.add_argument("--epic-play", metavar="APP", help="abre un juego de Epic con el motor propio")
    ap.add_argument("--gta-setup", action="store_true", help="prepara GTA V: Visual C++, Rockstar Launcher, Social Club")
    ap.add_argument("--egl-install", action="store_true", help="instala el programa de Epic Games en el motor (como Steam)")
    ap.add_argument("--egl-open", action="store_true", help="abre el programa de Epic Games")
    ap.add_argument("--reset", action="store_true", help="destraba el motor: cierra Steam, Epic y juegos colgados")
    ap.add_argument("--epic-pause", metavar="APP", help="pausa una descarga de Epic")
    ap.add_argument("--epic-cancel", metavar="APP", help="cancela una descarga de Epic y borra lo descargado")
    ap.add_argument("--steam-pause", action="store_true", help="pausa las descargas de Steam (cierra Steam)")
    ap.add_argument("--game-settings", metavar="JUEGO", help="ajustes propios de un juego (730, steam:730, epic:APP), en JSON")
    ap.add_argument("--game-set", nargs="+", metavar=("JUEGO", "CLAVE=valor"),
                    help="cambia ajustes de un juego (CLAVE=valor …; __reset__ vuelve al general)")
    ap.add_argument("--report", nargs=2, metavar=("JUEGO", "ESTADO"),
                    help="cómo anduvo un juego: perfecto/problemas/no/reintentar/descartar/borrar")
    ap.add_argument("--support-bundle", action="store_true", help="guarda en el Escritorio un .zip con los registros")
    ap.add_argument("--shortcut", metavar="JUEGO", help="crea en el Escritorio un acceso directo para jugar")
    ap.add_argument("--setup-motor", metavar="ARCHIVO", help="instala el motor desde NeoEngine-motor.tar.xz")
    ap.add_argument("--update-joystick", action="store_true", help="suma al motor instalado el soporte de joysticks de la app")
    ap.add_argument("--setup-gptk", metavar="DMG", help="instala D3DMetal desde el Game Porting Toolkit de Apple")
    ap.add_argument("--setup-steam", nargs="?", const="cs2", metavar="BOTELLA", help="crea la botella e instala Steam")
    ap.add_argument("--remove-bottle", metavar="BOTELLA", help="borra una botella de prueba")
    ap.add_argument("--package", metavar="APP", help="arma «Neo Launcher para compartir» en el Escritorio")
    ap.add_argument("--ac-play", nargs="?", const="{}", metavar="JSON",
                    help="Assetto Corsa sin su menú: arma la carrera (auto, pista, modo) y abre la simulación")
    args = ap.parse_args()


    if args.game_settings or args.game_set or args.report or args.support_bundle or args.shortcut:
        real_stdout, sys.stdout = sys.stdout, sys.stderr
        try:
            cfg = load_config()
            if args.game_settings:
                data0: Any = api_game_settings(cfg, norm_game_key(args.game_settings))
            elif args.game_set:
                data0 = game_set(cfg, norm_game_key(args.game_set[0]), args.game_set[1:])
            elif args.report:
                data0 = set_report(norm_game_key(args.report[0]), args.report[1])
            elif args.support_bundle:
                data0 = support_bundle(cfg)
            else:
                data0 = make_shortcut(cfg, norm_game_key(args.shortcut))
        finally:
            sys.stdout = real_stdout
        sys.stdout.write(json.dumps(data0, ensure_ascii=False))
        return 0

    if args.epic_login is not None or args.epic_logout:
        real_stdout, sys.stdout = sys.stdout, sys.stderr
        try:
            data = epic_login(args.epic_login) if args.epic_login is not None else epic_logout()
        finally:
            sys.stdout = real_stdout
        sys.stdout.write(json.dumps(data, ensure_ascii=False))
        return 0

    if args.json or args.set:
        # Modo API: cualquier mensaje va a stderr para que stdout sea JSON puro.
        real_stdout, sys.stdout = sys.stdout, sys.stderr
        try:
            cfg = load_config()
            if args.set:
                data: Any = api_set(cfg, args.set)
            elif args.json == "library":
                data = api_library(cfg)
            elif args.json == "status":
                data = api_status(cfg)
            elif args.json == "settings":
                data = api_settings(cfg)
            elif args.json == "epic":
                data = api_epic(cfg)
            elif args.json == "compat":
                data = compat_info(download=True)
            elif args.json == "ac":
                data = api_ac(cfg)
            elif args.json == "setup":
                data = api_setup(cfg)
            else:
                data = api_last_session()
        finally:
            sys.stdout = real_stdout
        sys.stdout.write(json.dumps(data, ensure_ascii=False))
        return 0

    if not is_macos():
        warn("Esto no es macOS: solo funcionan --dry-run y los generadores.")
    global GUI_MODE
    GUI_MODE = bool(args.gui)
    cfg = load_config()
    if args.hud:
        cfg["metal_hud"] = True
        cfg["_force_hud"] = True
    if args.reset:
        reset_engine(cfg)
        return 0
    if args.setup_motor:
        return 0 if job_running("setup-motor") else setup_motor(Path(args.setup_motor).expanduser())
    if args.update_joystick:
        return 0 if job_running("setup-joystick") else update_engine_joysticks()
    if args.setup_gptk:
        return 0 if job_running("setup-gptk") else setup_gptk(Path(args.setup_gptk).expanduser())
    if args.setup_steam:
        return 0 if job_running("setup-steam") else setup_steam(cfg, args.setup_steam)
    if args.remove_bottle:
        return remove_test_bottle(args.remove_bottle)
    if args.package:
        return 0 if job_running("setup-paquete") else package_for_sharing(cfg, Path(args.package).expanduser())
    if args.epic_pause or args.epic_cancel:
        return epic_download_control(args.epic_pause or args.epic_cancel, "pause" if args.epic_pause else "cancel")
    if args.steam_pause:
        return steam_pause_downloads(cfg)
    if args.epic_setup:
        return 0 if job_running("epic-setup") else epic_setup()
    if args.epic_refresh:
        return 0 if job_running("epic-biblioteca") else epic_refresh_library()
    if args.epic_install:
        return 0 if job_running(args.epic_install) else epic_install(cfg, args.epic_install)
    if args.epic_uninstall:
        return 0 if job_running(args.epic_uninstall) else epic_uninstall(cfg, args.epic_uninstall)
    if args.egl_install:
        return 0 if job_running("egl-install") else egl_install(cfg)
    if args.egl_open:
        return 0 if egl_open(cfg) else 1
    if args.gta_setup:
        return 0 if job_running("gta-setup") else gta_setup(cfg)
    if args.epic_play:
        if not is_macos():
            bad("Solo en macOS.")
            return 1
        return epic_play(cfg, args.epic_play)
    if args.ac_play is not None:
        try:
            opts = json.loads(args.ac_play or "{}")
        except ValueError:
            opts = {}
        return ac_play(cfg, opts if isinstance(opts, dict) else {})
    if args.install or args.uninstall or args.store:
        appid = args.install or args.uninstall or args.store
        if not appid.isdigit():
            bad("APPID inválido: %s" % appid)
            return 1
        verb = "install" if args.install else ("uninstall" if args.uninstall else "store")
        return 0 if steam_url(cfg, "steam://%s/%s" % (verb, appid)) else 1
    try:
        if args.play and str(args.play) == AC_APPID:
            return ac_play(cfg)     # su menú no anda con Wine: carrera armada por Neo Launcher
        if args.play:
            launch(cfg, appid=args.play)
            return 0
        if args.diag:
            title("Diagnóstico")
            run_diagnostics(cfg, interactive=False)
        elif args.dry_run:
            launch(cfg, dry_run=True)
        elif args.write_cfg:
            ctx = resolve_context(cfg)
            if ctx["errors"]:
                for e in ctx["errors"]:
                    bad(e)
                return 1
            write_game_configs(cfg, ctx)
        elif args.steam:
            open_steam(cfg)
        elif args.launch:
            launch(cfg)
        else:
            main_menu(cfg)
    except KeyboardInterrupt:
        print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
