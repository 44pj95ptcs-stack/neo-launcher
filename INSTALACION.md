# Cómo instalar Neo Launcher

[Read in English](INSTALL.md)

## Antes de empezar

- Una Mac con Apple Silicon (las Mac con Intel no funcionan).
- macOS 15.4 (Sequoia) o más nuevo.
- Un Apple ID gratuito.
- Unos 10 GB libres, más el espacio de tus juegos.
- Conexión a internet.

## 1. Instalar la app

1. Bajá `NeoLauncher.dmg` desde [Releases](../../releases).
2. Abrilo y arrastrá **Neo Launcher** a **Aplicaciones**.
3. Abrí Neo Launcher **desde Aplicaciones**. Si tenías una versión anterior en el Dock, ese ícono puede seguir apuntando a la vieja.
4. La primera vez macOS bloquea la app, porque no está firmada con un certificado de desarrollador de Apple. Andá a **Ajustes del Sistema › Privacidad y seguridad**, bajá hasta el final y tocá **Abrir igual**.

## 2. Asistente de instalación

La primera vez que abrís la app aparece un asistente de 4 pasos.

1. **Python.** Si tu Mac no tiene las herramientas de desarrollo de Apple, el asistente baja un Python portátil (unos 20 MB). No tenés que hacer nada.
2. **Motor.** Viene adentro de la app y se instala solo en 2 a 5 minutos. Si tu Mac todavía no tiene Rosetta 2 de Apple, macOS te pide tu contraseña para instalarlo: los juegos de Windows lo necesitan.
3. **D3DMetal.** Apple no permite repartirlo, así que cada usuario lo baja por su cuenta:
   1. Con el enlace del asistente, abrí la página del Game Porting Toolkit de Apple e iniciá sesión con tu Apple ID.
   2. Bajá **Game Porting Toolkit 3.0** (`Game_Porting_Toolkit_3.0.dmg`). Es la versión probada; la 4 todavía no se probó.
   3. Volvé al asistente, tocá **«Elegir el archivo descargado…»** y elegí el `.dmg`. No hace falta que lo abras vos.
4. **Steam.** El asistente crea una «botella» de Windows e instala Steam adentro. La primera vez Steam se actualiza solo (alrededor de 1 GB) y puede colgarse al reiniciarse. Neo Launcher lo detecta y lo vuelve a abrir. Esperá a que aparezca la ventana para iniciar sesión en Steam.

## 3. Iniciar sesión en Steam y Epic

Entrá en **Ajustes** e instalá Steam y Epic o iniciá sesión en ellos. Cuando veas **«Conectado como…»**, ya podés jugar.

## Solución de problemas

**«No se puede abrir Neo Launcher porque Apple no puede comprobar si contiene software malicioso».**
Andá a Ajustes del Sistema › Privacidad y seguridad y tocá **Abrir igual**.

**«Neo Launcher está dañado y no se puede abrir».**
Les pasa a las apps sin firma que se bajan de internet. Abrí la Terminal y ejecutá:

```bash
xattr -dr com.apple.quarantine "/Applications/Neo Launcher.app"
```

Después abrí la app de nuevo.

**«No pude crear la botella» o «código -11» al instalar Steam.**
La versión 2.1 tenía un error en macOS anteriores al 27. Instalá la 2.1.1 o una más nueva: antes cerrá Neo Launcher y borrá la carpeta `NeoEngine` de tu carpeta de usuario y la app de Aplicaciones.

**Falla el paso de D3DMetal.**
- Fijate que el archivo sea el `.dmg` original de **Game Porting Toolkit 3.0** de Apple.
- En el Finder, expulsá los discos «Game Porting Toolkit» o «Evaluation environment» que hayan quedado de intentos anteriores y elegí el archivo otra vez.
- Si dice «Operación no permitida», fijate que tengas la última versión de Neo Launcher.

**«Falta espacio».**
Mientras se instala, el motor necesita unas cuatro veces el tamaño de su archivo. Liberá espacio y probá de nuevo.

**Steam se queda trabado en la actualización o muestra una ventana en blanco.**
Esperá unos minutos: Neo Launcher lo reinicia solo. Si a los 15 minutos sigue igual, cerrá Neo Launcher y abrilo de nuevo.

**Un juego no arranca.**
Mirá su insignia de compatibilidad. Los juegos con anti-cheat a nivel kernel no funcionan en Mac. Si debería andar, andá a **Ajustes › Ayuda › «Crear informe»** y abrí un issue con el `.zip` adjunto, o mandalo por mail a neoengine.launcher@gmail.com.

**La Mac se pone lenta o se congela mientras jugás.**
En Macs con 8 GB de RAM, cerrá los navegadores, Xcode y otras apps pesadas antes de jugar.

## Registros

Los registros de la instalación quedan en `~/NeoEngine/logs/`:

| Archivo | Paso |
|---|---|
| `setup_motor.log` | Motor |
| `setup_d3dmetal.log` | D3DMetal |
| `setup_steam.log` | Steam |

## Desinstalar

1. Cerrá Neo Launcher y arrastrala de Aplicaciones a la Papelera.
2. Borrá la carpeta `~/NeoEngine`. **Ojo:** ahí están tus juegos instalados y la botella de Steam.
3. Opcional:
   - `~/Library/Application Support/CS2Launcher`: ajustes del launcher.
   - `~/.config/legendary`: tu sesión de Epic. Otras apps que usan legendary comparten esta carpeta.
   - Los accesos directos de juegos en el Escritorio.
