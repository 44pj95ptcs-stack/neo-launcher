# Neo Launcher

**Jugá juegos de Windows de Steam y Epic en Macs con Apple Silicon. Gratis y de código abierto.**

[Read in English](README.md) · [Página web](https://44pj95ptcs-stack.github.io/neo-launcher/) · [☕ Invitame un cafecito](https://cafecito.app/neo-engine)

Neo Launcher es una app nativa de macOS que instala, organiza y abre juegos de Windows con su propio motor, **NeoEngine**: Wine compilado desde el código fuente de CrossOver de CodeWeavers, más D3DMetal de Apple para traducir DirectX 11 y 12 a Metal. No necesitás licencia de CrossOver ni usar la Terminal.

> Proyecto independiente. No está afiliado a Apple, Valve, Epic Games ni CodeWeavers, ni cuenta con su respaldo.

## Funciones

- **App nativa** hecha en SwiftUI. No usa interfaz web y consume pocos recursos.
- **NeoEngine:** Wine (código de CrossOver 26.3) + D3DMetal + MSync, con un arreglo para que funcionen los ayudantes web de Steam y de Epic.
- **Steam y Epic en una sola biblioteca:** los juegos que están en tu Mac y también (con la sesión iniciada) los que tenés en tu cuenta y todavía no bajaste. Epic funciona con [legendary](https://github.com/derrod/legendary).
- **Tienda:** ofertas de Steam y de Epic.
- **Descargas** con pausa y cancelación, que siguen aunque cierres la app.
- **Ajustes por juego:** escalado MetalFX, HUD de FPS, modo de sincronización y argumentos de inicio.
- **Compatibilidad:** insignias, detección de cierres inesperados y filtro de juegos cuyo anti-cheat no funciona en Mac (datos de [AreWeAntiCheatYet](https://areweanticheatyet.com)).
- **Accesos directos** a tus juegos en el Escritorio.
- **Informe de soporte:** un botón arma un `.zip` con los registros para adjuntar cuando reportás un error.
- **Asistente de primer inicio:** no hace falta usar la Terminal.

## Juegos probados

| Juego | Tienda | Estado |
|---|---|---|
| Counter-Strike 2 | Steam | Funciona |
| Grand Theft Auto V Enhanced | Epic | Funciona |
| Assetto Corsa | Steam | Funciona. Su menú original no corre en Wine, así que Neo Launcher arranca la carrera directamente. |

Probado en una MacBook Neo (A18 Pro, 8 GB de RAM) con macOS 27. El motor está compilado para abrir desde macOS 15.4, pero todavía no se probó en una Mac con una versión anterior. Si lo probás, contanos cómo te fue.

## Requisitos

- Una Mac con **Apple Silicon** (M1 o más nueva, o MacBook Neo). Las Mac con Intel no funcionan, porque D3DMetal necesita Apple Silicon.
- **macOS 15.4 (Sequoia) o más nuevo.**
- Un **Apple ID** gratuito, para bajar el Game Porting Toolkit de Apple.
- Unos **10 GB libres** para el motor y Steam, más el espacio de tus juegos.
- Conexión a internet durante la instalación.

## Instalación

1. Bajá `NeoLauncher.dmg` desde [Releases](../../releases).
2. Abrilo y arrastrá **Neo Launcher** a **Aplicaciones**.
3. Abrila desde Aplicaciones. La primera vez macOS la va a bloquear, porque la app no está firmada con un certificado de desarrollador de Apple. Andá a **Ajustes del Sistema › Privacidad y seguridad** y tocá **Abrir igual**.
4. Seguí el asistente de 4 pasos.

Guía completa paso a paso y solución de problemas: **[INSTALACION.md](INSTALACION.md)**.

## Compilar desde el código

Necesitás las herramientas de línea de comandos de Xcode (`xcode-select --install`), Homebrew y Rosetta 2. `bash neo_engine.sh doctor` revisa todo sin instalar nada.

```bash
bash neo_engine.sh build     # compila NeoEngine en ~/NeoEngine desde el código de Wine de CrossOver (1 a 2 horas)
bash neo_engine.sh gptk ~/Downloads/Game_Porting_Toolkit_3.0.dmg   # le agrega D3DMetal al motor
bash build.sh                # arma Neo Launcher.app al lado de estos archivos
```

Si al compilar te dice que no aceptaste la licencia de Xcode, ejecutá antes `sudo xcodebuild -license accept`.

Archivos:

```
cs2_launcher.py       Motor en Python: juegos, descargas, asistente de instalación y empaquetado
NeoLauncher.swift     App nativa (SwiftUI)
neo-launcher          Arranque de la app
neo_engine.sh         Compila NeoEngine (Wine + arreglos), instala D3DMetal y crea las botellas
stub_epic.c           Ayudante para GTA V (Epic)
build.sh              Arma Neo Launcher.app con estos archivos
Info.plist            Ajustes del paquete de la app
AppIcon.icns          Ícono de la app
```

## Limitaciones

- Los juegos con anti-cheat a nivel kernel (por ejemplo, Valorant o Fortnite) no funcionan con ningún motor de Wine. Neo Launcher los oculta o te ofrece jugarlos en la nube.
- No todos los juegos de Windows andan. Mirá la insignia de compatibilidad antes de bajar uno.
- En Macs con 8 GB de RAM, cerrá otras apps (navegadores, Xcode) mientras jugás.
- La app todavía no está notarizada por Apple; por eso hace falta el paso de «Abrir igual».

## Licencias

- **Neo Launcher** (app, motor en Python y scripts): GPL-3.0 o posterior. Ver [LICENSE](LICENSE).
- **NeoEngine** es Wine, compilado desde el código de CrossOver de CodeWeavers: LGPL-2.1 o posterior. Los parches que aplica `neo_engine.sh` tienen la misma licencia. Cada versión publicada incluye el código fuente completo (`NeoLauncher-codigo-fuente.zip`).
- **D3DMetal / Game Porting Toolkit** es de Apple y **no viene incluido**. Cada usuario lo baja de Apple con su propio Apple ID, bajo los términos de la licencia de Apple.
- **legendary** (cliente de Epic): GPL-3.0.
- Steam, Epic Games y los nombres de los juegos son marcas de sus respectivos dueños.

## Apoyar el proyecto

Neo Launcher es gratis y lo va a seguir siendo. Si te sirve, podés invitarme un cafecito: ayuda a probar más juegos y a pagar la membresía de Apple Developer para firmar la app, así abre sin el paso de «Abrir igual». Donar no desbloquea nada: todas las funciones son para todos.

☕ **[cafecito.app/neo-engine](https://cafecito.app/neo-engine)** · También está en la app: **Ajustes › Apoyar Neo Launcher**.

## Cómo colaborar

Podés reportar errores y mandar pull requests. Cuando reportes un error, adjuntá el informe de soporte: en la app, andá a **Ajustes › Ayuda › «Crear informe»**. Guarda un `.zip` con los registros, sin contraseñas. Revisá lo que contiene antes de publicarlo.

Contacto: **neoengine.launcher@gmail.com**
