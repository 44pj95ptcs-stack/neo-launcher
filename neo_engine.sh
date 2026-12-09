#!/bin/bash
# =============================================================================
#  Neo Engine · tu propio "CrossOver" para GTAV Neo Launcher
# -----------------------------------------------------------------------------
#  Compila en tu Mac el Wine que publica CodeWeavers (el núcleo LGPL de
#  CrossOver: Wine 11 + sus parches, msync y los hooks de D3DMetal en
#  winemac.drv) y le agrega D3DMetal de Apple (Game Porting Toolkit), que
#  descargás vos desde developer.apple.com. Nada propietario se redistribuye.
#
#  Lo que NO tiene (es cerrado en CrossOver): la interfaz, cxstart y la base de
#  reglas por juego (cxcompatdb.so).
#
#  Uso:
#    bash neo_engine.sh doctor              revisa requisitos (no instala nada)
#    bash neo_engine.sh build [--jobs N]    compila el motor (1-2 h la primera vez)
#    bash neo_engine.sh gptk [ruta.dmg]     instala D3DMetal desde GPTK 3
#    bash neo_engine.sh gptk-remove         quita D3DMetal y restaura los DLL originales
#    bash neo_engine.sh bottle [NOMBRE]     crea una botella Windows 10 (por defecto GTA)
#    bash neo_engine.sh fix [--jobs N]      arreglos: CRT, Vulkan, D3DMetal, Social Club, GTA V Enhanced
#    bash neo_engine.sh dist [--jobs N]     motor para repartir: abre desde macOS 15.4 (no toca el tuyo)
#    bash neo_engine.sh probe               sonda DirectX (DXGI/D3D11/D3D10.1/D3D12) en la botella
#    bash neo_engine.sh windows [--list]    trae al frente las ventanas de la botella (o solo las lista)
#    bash neo_engine.sh status              motores, D3DMetal y botellas
#
#  Variables: CX_VERSION (26.3.0) · NEO_ROOT (~/NeoEngine) · NEO_YES=1 (sin preguntas)
#
#  Homebrew ya no instala la variante Intel en Apple Silicon (Homebrew 7: Intel
#  pasó a Tier 3). Por eso las herramientas (bison, pkgconf, mingw-w64) salen
#  del Homebrew arm64 normal, y las bibliotecas x86_64 que Wine carga (GMP,
#  Nettle, libtasn1, GnuTLS, FreeType) se compilan acá, con versiones y sha256
#  fijados, dentro de ~/NeoEngine/deps.
#
#  Receta basada en el trabajo publicado de gilnoh/wine-workbench-macos, Gcenx
#  y las fórmulas de Homebrew.
# =============================================================================
set -euo pipefail

# Ruta real (sin enlaces): si la carpeta de usuario termina en punto, ~/NeoEngine es un enlace a
# /Users/Shared/NeoEngine-<uid> y Wine tiene que ver esa ruta (ver _wine_unsafe en cs2_launcher.py).
NEO_ROOT="${NEO_ROOT:-$(cd "$HOME/NeoEngine" 2>/dev/null && pwd -P || echo "$HOME/NeoEngine")}"
CX_VERSION="${CX_VERSION:-26.3.0}"
SRC_URL_BASE="https://media.codeweavers.com/pub/crossover/source"
GPTK_URL="https://developer.apple.com/games/game-porting-toolkit/"
BREW="/opt/homebrew/bin/brew"
PKGS_HOST="bison pkgconf mingw-w64"
DEPLOY_TARGET="11.0"   # evita el bug de libtool viejo (enlace flat_namespace en macOS 11+)
# macOS mínimo del motor (el mismo que pide D3DMetal 3.0). Sin fijarlo, Wine queda pidiendo el macOS
# de la Mac que lo compila (por ejemplo 27.2) y en cualquier Mac más vieja no abre.
WINE_DEPLOY_TARGET="${WINE_DEPLOY_TARGET:-15.4}"
# nombre|versión|sha256|url principal|url alternativa
DEPS_LIST="gmp|6.3.0|a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898|https://ftpmirror.gnu.org/gmp/gmp-6.3.0.tar.xz|https://gmplib.org/download/gmp/gmp-6.3.0.tar.xz
nettle|4.0|3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094|https://ftpmirror.gnu.org/nettle/nettle-4.0.tar.gz|https://ftp.gnu.org/gnu/nettle/nettle-4.0.tar.gz
libtasn1|4.21.0|1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87|https://ftpmirror.gnu.org/libtasn1/libtasn1-4.21.0.tar.gz|https://ftp.gnu.org/gnu/libtasn1/libtasn1-4.21.0.tar.gz
gnutls|3.8.14|7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a|https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz|https://mirrors.dotsrc.org/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz
freetype|2.15.0|93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5|https://downloads.sourceforge.net/project/freetype/freetype2/2.15.0/freetype-2.15.0.tar.xz|https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz
SDL2|2.32.10|5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165|https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.tar.gz|https://www.libsdl.org/release/SDL2-2.32.10.tar.gz"
DRY="${NEO_DRY_RUN:-0}"
SKIP_PREFLIGHT="${NEO_SKIP_PREFLIGHT:-0}"
JOBS=""

# ---------- salida ----------
if [ -t 1 ]; then B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; C=$'\033[36m'; N=$'\033[0m'
else B=""; G=""; Y=""; R=""; C=""; N=""; fi
step() { printf '\n%s==> %s%s\n' "$B$C" "$*" "$N"; }
ok()   { printf '  %s✓%s %s\n' "$G" "$N" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$N" "$*"; }
die()  { printf '\n%s✗ %s%s\n' "$R" "$*" "$N" >&2; exit 1; }
run()  { if [ "$DRY" = 1 ]; then printf '  [dry-run] %s\n' "$*"; else "$@"; fi; }
confirm() {
    [ "${NEO_YES:-0}" = 1 ] && return 0
    printf '  %s [s/N] ' "$1"; read -r ans || return 1
    case "$ans" in s|S|si|SI|Si|y|Y|yes) return 0 ;; esac
    return 1
}

engine_dir() { echo "${NEO_ENGINE_DIR:-$NEO_ROOT/engine/winecx-$CX_VERSION}"; }
src_dir()    { echo "$NEO_ROOT/src/crossover-$CX_VERSION"; }
build_dir()  { echo "${NEO_BUILD_DIR:-$NEO_ROOT/build/winecx-$CX_VERSION}"; }
deps_dir()   { echo "$NEO_ROOT/deps"; }
tools_dir()  { echo "$NEO_ROOT/tools/bin"; }
wine_env() {
    export DYLD_FALLBACK_LIBRARY_PATH="$(deps_dir)/lib:/usr/lib"
    export WINEDEBUG="${WINEDEBUG:--all}"
}

# ---------- requisitos ----------
check_platform() {
    [ "$SKIP_PREFLIGHT" = 1 ] && return 0
    [ "$(uname -s)" = "Darwin" ] || die "Este script es solo para macOS."
    if [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = "1" ]; then
        die "Estás en una terminal x86_64 (Rosetta). Abrí una Terminal normal (arm64) y volvé a ejecutar."
    fi
    [ "$(uname -m)" = "arm64" ] || warn "No es Apple Silicon: este motor está pensado para M/A-series."
    case "$NEO_ROOT" in *" "*) die "NEO_ROOT no puede tener espacios (make no los tolera): $NEO_ROOT" ;; esac
}

doctor() {
    local fail=0 v major free ram
    step "Requisitos"
    check_platform
    if [ "$SKIP_PREFLIGHT" != 1 ]; then
        v="$(sw_vers -productVersion)"; major="${v%%.*}"
        if [ "$major" -ge 15 ]; then ok "macOS $v"; else warn "macOS $v: ROSETTA_ADVERTISE_AVX necesita macOS 15+"; fail=1; fi
        if arch -x86_64 /usr/bin/true 2>/dev/null; then ok "Rosetta 2"; else warn "Falta Rosetta 2"; fail=1; fi
        if xcode-select -p >/dev/null 2>&1; then ok "Command Line Tools: $(xcode-select -p)"; else warn "Faltan las Command Line Tools de Xcode"; fail=1; fi
        if [ -x "$BREW" ]; then ok "Homebrew (arm64) en /opt/homebrew"; else warn "Falta Homebrew en /opt/homebrew (build lo instala)"; fi
        free="$(df -g "$HOME" | awk 'NR==2{print $4}')"
        if [ "${free:-0}" -ge 15 ]; then ok "Espacio libre: ${free} GB"; else warn "Solo ${free} GB libres: hacen falta ~15 GB para compilar"; fail=1; fi
        ram=$(( $(sysctl -n hw.memsize) / 1073741824 ))
        if [ "$ram" -le 8 ]; then warn "RAM: ${ram} GB. Compila bien, pero cerrá apps pesadas mientras tanto."; else ok "RAM: ${ram} GB"; fi
    fi
    [ "$fail" = 0 ] && ok "Listo para compilar" || warn "Hay requisitos pendientes (build intenta resolverlos)"
    return 0
}

ensure_rosetta() {
    arch -x86_64 /usr/bin/true 2>/dev/null && { ok "Rosetta 2"; return; }
    warn "Rosetta 2 no está instalado (se necesita para compilar y para jugar)."
    confirm "¿Instalarlo ahora? (pide tu contraseña)" || die "Instalalo con: sudo softwareupdate --install-rosetta --agree-to-license"
    run sudo softwareupdate --install-rosetta --agree-to-license
}

ensure_clt() {
    xcode-select -p >/dev/null 2>&1 && { ok "Command Line Tools"; return; }
    run xcode-select --install || true
    die "Se abrió el instalador de las Command Line Tools. Cuando termine, volvé a ejecutar: bash $0 build"
}

ensure_brew() {
    # Homebrew arm64 normal (Tier 1). Solo aporta herramientas de compilación,
    # que no necesitan ser x86_64: bison, pkg-config y el compilador cruzado mingw-w64.
    if [ ! -x "$BREW" ]; then
        warn "Hace falta Homebrew (el normal, en /opt/homebrew) para bison, pkgconf y mingw-w64."
        confirm "¿Instalarlo ahora? (pide tu contraseña)" || die "Cancelado."
        run /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        [ "$DRY" = 1 ] || [ -x "$BREW" ] || die "No se pudo instalar Homebrew."
    fi
    ok "Homebrew (arm64)"
    local p
    for p in $PKGS_HOST; do
        if [ "$DRY" != 1 ] && "$BREW" list --versions "$p" >/dev/null 2>&1; then
            ok "$p"
        else
            printf '  … instalando %s\n' "$p"
            run "$BREW" install "$p" || die "Falló la instalación de $p"
        fi
    done
}

make_toolbin() {
    # Carpeta aislada con SOLO las herramientas necesarias: así configure no ve
    # nada más de /opt/homebrew (bibliotecas arm64 que romperían el build x86_64).
    local T hb f
    T="$(tools_dir)"; hb="${HB_PREFIX:-/opt/homebrew}"
    rm -rf "$T"; mkdir -p "$T"
    for f in "$hb"/opt/bison/bin/bison "$hb"/opt/bison/bin/yacc "$hb"/bin/pkg-config "$hb"/bin/pkgconf "$hb"/bin/*-w64-mingw32-*; do
        [ -e "$f" ] && ln -sf "$f" "$T/$(basename "$f")"
    done
    [ "$DRY" = 1 ] && return 0
    for f in bison pkg-config x86_64-w64-mingw32-gcc i686-w64-mingw32-gcc; do
        [ -e "$T/$f" ] || die "Falta la herramienta $f (¿se instalaron bison, pkgconf y mingw-w64?)"
    done
    ok "Herramientas aisladas en $T"
}

# ---------- bibliotecas x86_64 (compiladas acá) ----------
fetch_verified() {  # nombre versión sha url1 url2 -> ruta del tarball
    local name="$1" ver="$2" sha="$3" u1="$4" u2="$5" dest got u
    dest="$NEO_ROOT/src/deps/$(basename "$u1")"
    mkdir -p "$NEO_ROOT/src/deps"
    if [ -s "$dest" ] && [ "$(shasum -a 256 "$dest" | awk '{print $1}')" = "$sha" ]; then echo "$dest"; return 0; fi
    for u in "$u1" "$u2"; do
        rm -f "$dest"
        if curl -fsSL --retry 2 -o "$dest" "$u"; then
            got="$(shasum -a 256 "$dest" | awk '{print $1}')"
            [ "$got" = "$sha" ] && { echo "$dest"; return 0; }
            printf '  ! sha256 incorrecto para %s desde %s\n' "$name" "$u" >&2
        fi
    done
    rm -f "$dest"
    return 1
}

# Vulkan para Wine: sin él, win32u no reconoce la GPU (d3dkmt), wined3d/Direct2D no crean
# dispositivo y la interfaz del Rockstar Games Launcher falla («failed to initialize»).
# CrossOver trae MoltenVK; acá se usa el oficial de Khronos (dylib universal, x86_64 incluido),
# en la ruta que el motor ya tiene grabada para libvulkan.
MVK_VER="1.4.2"
MVK_SHA="f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e"
MVK_URL="https://github.com/KhronosGroup/MoltenVK/releases/download/v$MVK_VER/MoltenVK-macos.tar"
moltenvk() {
    local D f tar tmp lib
    D="$(deps_dir)"; f="$D/lib/libvulkan.1.dylib"
    if [ -f "$f" ] && [ -f "$D/.built-moltenvk-$MVK_VER" ]; then ok "Vulkan: MoltenVK $MVK_VER ya instalado"; return 0; fi
    if [ "$DRY" = 1 ]; then printf '  [dry-run] MoltenVK %s -> %s\n' "$MVK_VER" "$f"; return 0; fi
    step "Vulkan para Wine: MoltenVK $MVK_VER (oficial de Khronos, sha256 verificado)"
    tar="$(fetch_verified moltenvk "$MVK_VER" "$MVK_SHA" "$MVK_URL" "$MVK_URL")" || die "No pude descargar MoltenVK $MVK_VER (o el sha256 no coincide)."
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-mvk.XXXXXX")"
    lib="MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"
    tar -xf "$tar" -C "$tmp" "$lib" || { rm -rf "$tmp"; die "El archivo de MoltenVK no trae $lib"; }
    if command -v lipo >/dev/null 2>&1 && ! lipo -archs "$tmp/$lib" 2>/dev/null | grep -qw x86_64; then
        rm -rf "$tmp"; die "Este MoltenVK no trae x86_64 (Wine corre bajo Rosetta)."
    fi
    mkdir -p "$D/lib"
    cp "$tmp/$lib" "$f"
    command -v xattr >/dev/null 2>&1 && xattr -d com.apple.quarantine "$f" 2>/dev/null || true
    rm -rf "$tmp"
    touch "$D/.built-moltenvk-$MVK_VER"
    ok "Vulkan: MoltenVK $MVK_VER en $f"
}

dep_configure_args() {
    local D="$1"
    case "$2" in
        gmp)      echo "--disable-shared --enable-static --with-pic --disable-assembly" ;;
        nettle)   echo "--disable-shared --enable-static --disable-documentation --libdir=$D/lib" ;;
        libtasn1) echo "--disable-shared --enable-static --with-pic --disable-doc --disable-valgrind-tests" ;;
        gnutls)   echo "--enable-shared --disable-static --libdir=$D/lib --disable-doc --disable-manpages --disable-tests --disable-tools --disable-cxx --disable-nls --disable-libdane --disable-heartbeat-support --without-p11-kit --without-idn --with-included-unistring --without-tpm --without-tpm2 --without-brotli --without-zstd --with-default-trust-store-file=/etc/ssl/cert.pem" ;;
        freetype) echo "--enable-shared --disable-static --without-png --without-harfbuzz --without-brotli --without-bzip2 --without-zlib" ;;
        # SDL2: Wine lo usa para joysticks (XInput de Xbox, PlayStation, Switch). Sin X11 aunque haya
        # XQuartz instalado: si no, la dylib quedaría atada a /opt/X11 y no abriría en otras Macs.
        SDL2)     echo "--enable-shared --disable-static --disable-video-x11 --disable-video-wayland --disable-hidapi-libusb --disable-oss --disable-jack --disable-pulseaudio --disable-pipewire --disable-sndio" ;;
    esac
}

build_deps() {
    local D T sdk name ver sha u1 u2 tgz inner log pid
    D="$(deps_dir)"; T="$(tools_dir)"; sdk="$1"
    step "Bibliotecas x86_64 para Wine (GMP, Nettle, libtasn1, GnuTLS, FreeType, SDL2)"
    mkdir -p "$D" "$NEO_ROOT/build/deps" "$NEO_ROOT/logs"
    inner="$NEO_ROOT/build/deps/neo-deps-inner.sh"
    cat > "$inner" <<EOF
#!/bin/bash
set -e
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
export PATH="$D/bin:$T:/usr/bin:/bin:/usr/sbin:/sbin"
export PKG_CONFIG_LIBDIR="$D/lib/pkgconfig"
export CC="clang -arch x86_64" CXX="clang++ -arch x86_64" CFLAGS="-O2" CXXFLAGS="-O2"
export CPPFLAGS="-I$D/include" LDFLAGS="-L$D/lib"
export SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET="$DEPLOY_TARGET"
export ac_cv_header_hvf_Scaler_h=no
[ "\$(uname -m)" = "x86_64" ] || { echo "ERROR: la shell no es x86_64"; exit 1; }
EOF
    while IFS='|' read -r name ver sha u1 u2; do
        [ -n "$name" ] || continue
        if [ -f "$D/.built-$name-$ver" ]; then ok "$name $ver (ya compilado)"; continue; fi
        if [ "$DRY" = 1 ]; then tgz="$NEO_ROOT/src/deps/$(basename "$u1")"
        else tgz="$(fetch_verified "$name" "$ver" "$sha" "$u1" "$u2")" || die "No se pudo descargar $name $ver con el sha256 esperado."; fi
        ok "$name $ver descargado y verificado (sha256)"
        cat >> "$inner" <<EOF
echo "=== $name $ver ==="
rm -rf "$NEO_ROOT/build/deps/$name-$ver" && mkdir -p "$NEO_ROOT/build/deps" && tar -xf "$tgz" -C "$NEO_ROOT/build/deps"
cd "$NEO_ROOT/build/deps/$name-$ver"
./configure --prefix="$D" --build=x86_64-apple-darwin $(dep_configure_args "$D" "$name")
make -j$JOBS
make install
touch "$D/.built-$name-$ver"
EOF
    done <<EOF
$DEPS_LIST
EOF
    echo "echo NEO_DEPS_OK" >> "$inner"
    chmod +x "$inner"
    log="$NEO_ROOT/logs/build-deps.log"
    if [ "$DRY" = 1 ]; then printf '  [dry-run] arch -x86_64 /bin/bash %s\n' "$inner"; cat "$inner"; return 0; fi
    printf '  … compilando (10-20 min). Log: %s\n' "$log"
    ( caffeinate -i arch -x86_64 /bin/bash "$inner" > "$log" 2>&1 ) &
    pid=$!
    wait_build "$pid" "$log" || true
    grep -q NEO_DEPS_OK "$log" || die "Falló la compilación de las bibliotecas. Últimas líneas:
$(tail -n 15 "$log")
Log completo: $log"
    ls "$D"/lib/libgnutls.*.dylib >/dev/null 2>&1 || die "No quedó libgnutls en $D/lib"
    ls "$D"/lib/libfreetype.*.dylib >/dev/null 2>&1 || die "No quedó libfreetype en $D/lib"
    [ -f "$D/lib/libSDL2-2.0.0.dylib" ] || die "No quedó libSDL2 en $D/lib (sin él, Wine no ve los joysticks)"
    ok "GnuTLS, FreeType y SDL2 x86_64 listos en $D/lib"
}

# ---------- fuente de CrossOver ----------
fetch_source() {
    local dir tgz url
    dir="$(src_dir)"; tgz="$NEO_ROOT/src/crossover-sources-$CX_VERSION.tar.gz"
    url="$SRC_URL_BASE/crossover-sources-$CX_VERSION.tar.gz"
    if [ -f "$dir/sources/wine/configure" ]; then ok "Fuente ya descargada: $dir"; return; fi
    mkdir -p "$NEO_ROOT/src"
    printf '  … descargando %s\n' "$url"
    run curl -fL --retry 3 -C - -o "$tgz" "$url" || die "No se pudo descargar la fuente de CrossOver $CX_VERSION (¿existe esa versión?)."
    mkdir -p "$dir"
    run tar -xzf "$tgz" -C "$dir"
    [ "$DRY" = 1 ] || [ -f "$dir/sources/wine/configure" ] || die "El tarball no tiene sources/wine/configure."
    ok "Fuente CrossOver $CX_VERSION lista ($(cat "$dir/sources/wine/VERSION" 2>/dev/null || echo '?'))"
}

# ---------- compilación ----------
inner_env() {
    # Todo lo que compila corre en una shell x86_64 con CC forzado: si no,
    # configure prueba contra arm64 y descarta gnutls/freetype/vulkan en silencio.
    local BD="$1" sdk="$2" D T
    D="$(deps_dir)"; T="$(tools_dir)"
    cat <<EOF
#!/bin/bash
set -e
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
export PATH="$D/bin:$T:/usr/bin:/bin:/usr/sbin:/sbin"
export PKG_CONFIG_LIBDIR="$D/lib/pkgconfig"
export CPPFLAGS="-I$D/include"
export LDFLAGS="-L$D/lib"
export SDKROOT="$sdk"
export MACOSX_DEPLOYMENT_TARGET="$WINE_DEPLOY_TARGET"
export CC="clang -arch x86_64"
export CXX="clang++ -arch x86_64"
[ "\$(uname -m)" = "x86_64" ] || { echo "ERROR: la shell de compilación no es x86_64"; exit 1; }
echo "bison: \$(bison --version | head -1)"
echo "mingw: \$(command -v x86_64-w64-mingw32-gcc) \$(command -v i686-w64-mingw32-gcc)"
mkdir -p "$BD" && cd "$BD"
EOF
}

write_inner_script() {
    local inner="$1" W="$2" BD="$3" E="$4" sdk="$5" seed="$6"
    inner_env "$BD" "$sdk" > "$inner"
    cat >> "$inner" <<EOF
# i386_CFLAGS: el código PE de 32 bits usa SSE y no x87 (Rosetta emula x87 muy lento)
"$W/configure" $seed \\
  --build=x86_64-apple-darwin --enable-archs=i386,x86_64 --prefix="$E" \\
  --disable-tests --with-mingw --with-freetype --with-gnutls \\
  --with-sdl --without-gstreamer --without-ffmpeg --without-x \\
  "i386_CFLAGS=-g -O2 -msse2 -mfpmath=sse"
make -j$JOBS
make install
echo NEO_BUILD_OK
EOF
    chmod +x "$inner"
}

soname_seed() {
    # Wine abre estas bibliotecas con dlopen por nombre suelto; se graban con
    # ruta absoluta a ~/NeoEngine/deps (si no, el motor pierde fuentes y TLS).
    local seed="" name pat f D
    D="$(deps_dir)"
    for name in freetype gnutls; do
        pat="libfreetype.[0-9]*.dylib"; [ "$name" = gnutls ] && pat="libgnutls.[0-9]*.dylib"
        f="$(ls "$D"/lib/$pat 2>/dev/null | head -n 1)"
        [ -z "$f" ] && [ "$DRY" = 1 ] && f="$D/lib/lib$name.N.dylib"
        [ -n "$f" ] && seed="$seed ac_cv_lib_soname_$name=$f"
    done
    # CrossOver (CW HACK 25909, dlls/win32u/vulkan.c) usa SONAME_LIBVULKAN sin
    # #ifdef: no compila con --without-vulkan. Se define apuntando a deps/lib;
    # si ahí no hay libvulkan, Wine sigue sin Vulkan (D3DMetal no lo usa).
    seed="$seed ac_cv_lib_soname_vulkan=$D/lib/libvulkan.1.dylib"
    # SDL2 (joysticks): winebus.sys lo abre con dlopen por este nombre
    if [ -f "$D/lib/libSDL2-2.0.0.dylib" ] || [ "$DRY" = 1 ]; then seed="$seed ac_cv_lib_soname_SDL2=$D/lib/libSDL2-2.0.0.dylib"; fi
    echo "$seed"
}

wait_build() {
    # En Terminal, una sola línea que se actualiza; desde el launcher (sin tty), una línea por minuto.
    local pid="$1" log="$2" start now last tty=0 n=0
    [ -t 1 ] && tty=1
    start=$(date +%s)
    while kill -0 "$pid" 2>/dev/null; do
        sleep 15; n=$((n+1))
        now=$(( $(date +%s) - start ))
        last="$(tail -n 1 "$log" 2>/dev/null | cut -c1-70)"
        if [ "$tty" = 1 ]; then printf '\r  ⏱  %02d:%02d  %-72s' $((now/60)) $((now%60)) "$last"
        elif [ $((n % 4)) = 0 ]; then printf '  ⏱  %02d:%02d  %s\n' $((now/60)) $((now%60)) "$last"; fi
    done
    [ "$tty" = 1 ] && printf '\n'
    wait "$pid"
}

build() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --jobs) JOBS="$2"; shift 2 ;;
            --version) CX_VERSION="$2"; shift 2 ;;
            *) die "Opción desconocida: $1" ;;
        esac
    done
    [ -n "$JOBS" ] || JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    local E W BD SDK SEED LOG INNER pid
    E="$(engine_dir)"; W="$(src_dir)/sources/wine"; BD="$(build_dir)"
    step "Neo Engine · compilando el Wine de CrossOver $CX_VERSION"
    check_platform
    if [ "$SKIP_PREFLIGHT" != 1 ]; then
        ensure_rosetta; ensure_clt; doctor >/dev/null
        ensure_brew
    fi
    make_toolbin
    if [ "$SKIP_PREFLIGHT" = 1 ]; then SDK="/SDK"; else
        SDK="$(DEVELOPER_DIR="$(xcode-select -p)" xcrun --sdk macosx --show-sdk-path)" || die "No se pudo resolver el SDK de macOS."
    fi
    ok "SDK: $SDK"
    build_deps "$SDK"
    moltenvk
    fetch_source
    apply_fixes "$W"
    mkdir -p "$NEO_ROOT/logs" "$BD"
    SEED="$(soname_seed)"
    LOG="$NEO_ROOT/logs/build-winecx-$CX_VERSION.log"
    INNER="$BD/neo-build-inner.sh"
    write_inner_script "$INNER" "$W" "$BD" "$E" "$SDK" "$SEED"
    step "Compilando con $JOBS procesos (log: $LOG)"
    warn "Tarda entre 45 y 120 minutos en un A18 Pro. Dejá la Mac enchufada; no se va a dormir."
    ok "Semillas: $SEED"
    if [ "$DRY" = 1 ]; then printf '  [dry-run] arch -x86_64 /bin/bash %s\n' "$INNER"; cat "$INNER"; return 0; fi
    mkdir -p "$E"
    ( caffeinate -i arch -x86_64 /bin/bash "$INNER" > "$LOG" 2>&1 ) &
    pid=$!
    wait_build "$pid" "$LOG" || true
    grep -q NEO_BUILD_OK "$LOG" || die "La compilación falló. Últimas líneas:
$(tail -n 15 "$LOG")
Log completo: $LOG"
    verify_engine
    get_addons
    write_manifest
    ok "Motor listo: $E"
    if find_gptk_volume >/dev/null 2>&1; then gptk; else
        step "Falta D3DMetal"
        printf '  Descargá "Game Porting Toolkit 3" (Evaluation environment for Windows games 3.0.dmg) de\n  %s\n  y ejecutá:  bash %s gptk ~/Downloads/<archivo>.dmg\n' "$GPTK_URL" "$0"
    fi
}

verify_engine() {
    local E BD cfg s a
    E="$(engine_dir)"; BD="$(build_dir)"; cfg="$BD/include/config.h"
    step "Verificando el motor"
    for s in SONAME_LIBFREETYPE SONAME_LIBGNUTLS SONAME_LIBVULKAN SONAME_LIBSDL2; do
        grep -q "define $s \"$(deps_dir)/" "$cfg" || die "configure no registró $s en $(deps_dir)."
        ok "$s"
    done
    for a in x86_64-windows i386-windows x86_64-unix; do
        [ -d "$E/lib/wine/$a" ] || die "Falta $E/lib/wine/$a"
    done
    ok "Arquitecturas x86_64 + i386 (WoW64)"
    grep -q "WINEMSYNC" "$(src_dir)/sources/wine/dlls/ntdll/unix/msync.c" 2>/dev/null && ok "msync incluido"
    ok "$(wine_env; "$E/bin/wine" --version 2>/dev/null || echo 'wine --version no respondió')"
}

get_addons() {
    local E addons mono gecko a
    E="$(engine_dir)"; addons="$(src_dir)/sources/wine/dlls/appwiz.cpl/addons.c"
    mono="$(grep -m1 '#define MONO_VERSION' "$addons" | tr -d '"' | awk '{print $3}')"
    gecko="$(grep -m1 '#define GECKO_VERSION' "$addons" | tr -d '"' | awk '{print $3}')"
    [ -n "$mono" ] && [ -n "$gecko" ] || { warn "No pude leer las versiones de Mono/Gecko"; return 0; }
    step "Complementos: wine-mono $mono · wine-gecko $gecko"
    mkdir -p "$E/share/wine/mono" "$E/share/wine/gecko"
    fetch_file "https://dl.winehq.org/wine/wine-mono/$mono/wine-mono-$mono-x86.msi" "$E/share/wine/mono/wine-mono-$mono-x86.msi"
    for a in x86 x86_64; do
        fetch_file "https://dl.winehq.org/wine/wine-gecko/$gecko/wine-gecko-$gecko-$a.msi" "$E/share/wine/gecko/wine-gecko-$gecko-$a.msi"
    done
}

fetch_file() {
    if [ -s "$2" ]; then ok "$(basename "$2")"; return 0; fi
    run curl -fsSL --retry 2 -o "$2.part" "$1" && run mv "$2.part" "$2" && ok "$(basename "$2")" \
        || warn "No se pudo descargar $(basename "$2") (se puede seguir)"
}

write_manifest() {
    local E wv
    E="$(engine_dir)"
    wv="$(sed -n 's/^Wine version //p' "$(src_dir)/sources/wine/VERSION" 2>/dev/null)"
    cat > "$E/neo-engine.json" <<EOF
{
  "name": "winecx-$CX_VERSION",
  "crossover_version": "$CX_VERSION",
  "wine_version": "${wv:-unknown}",
  "built": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')",
  "source": "$SRC_URL_BASE/crossover-sources-$CX_VERSION.tar.gz",
  "configure": "--build=x86_64-apple-darwin --enable-archs=i386,x86_64 --disable-tests --with-mingw --with-freetype --with-gnutls --with-sdl --without-gstreamer --without-ffmpeg --without-x i386_CFLAGS=-msse2 -mfpmath=sse",
  "deps": "$(echo "$DEPS_LIST" | awk -F'|' '{printf "%s %s; ", $1, $2}')",
  "fixes": "$FIX_IDS"
}
EOF
}

# ---------- D3DMetal (Game Porting Toolkit) ----------
VOLUMES_DIR="${NEO_VOLUMES:-/Volumes}"

find_gptk_volume() {
    local v
    for v in "$VOLUMES_DIR/Evaluation environment for Windows games"* "$VOLUMES_DIR/Game Porting Toolkit"*; do
        [ -d "$v/redist/lib" ] && { echo "$v"; return 0; }
    done
    return 1
}

# Discos de GPTK que quedaron montados (intentos anteriores o doble clic en el Finder): con varias
# copias del mismo disco montadas, macOS deja de montar otra («sistemas de archivos que no pueden montarse»).
gptk_stale_unmount() {
    local v
    for v in "$VOLUMES_DIR/Evaluation environment for Windows games"* "$VOLUMES_DIR/Game Porting Toolkit"*; do
        [ -d "$v" ] || continue
        hdiutil detach "$v" -quiet 2>/dev/null || hdiutil detach "$v" -force -quiet 2>/dev/null || true
    done
}

# Discos de GPTK que montó esta ejecución: se desmontan al terminar, aunque falle (el de adentro primero).
GPTK_OUTER=""; GPTK_INNER=""
gptk_unmount() {
    local v
    for v in "$GPTK_INNER" "$GPTK_OUTER"; do
        [ -n "$v" ] && { hdiutil detach "$v" -quiet 2>/dev/null || hdiutil detach "$v" -force -quiet 2>/dev/null || true; }
    done
    GPTK_INNER=""; GPTK_OUTER=""
}

attach_ro() {  # monta un .dmg de solo lectura y dice dónde quedó (con espacios, por eso el tab); nada si falla
    local out
    if ! out="$(hdiutil attach -nobrowse -readonly "$1" 2>&1)"; then
        printf '%s\n' "$out" | grep -v -i "deprecated" >&2 || true
        return 0
    fi
    printf '%s\n' "$out" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -n 1
}

copy_tree() {  # copia preservando symlinks (los .framework los usan)
    if command -v ditto >/dev/null 2>&1; then ditto "$1" "$2"; else mkdir -p "$2"; cp -a "$1/." "$2/"; fi
}

is_d3d_module() {
    case "$1" in
        d3d9.*|d3d10.*|d3d10_1.*|d3d10core.*|d3d11.*|d3d12.*|d3d12core.*|dxgi.*|dxcore.*|atidxx64.*|atiadlxx.*|nvapi64.*|nvngx.*|nvofapi64.*) return 0 ;;
    esac
    return 1
}

gptk() {
    local E src="${1:-}" vol="" attached="" bak rel base dest n_new=0 n_rep=0 n_keep=0 ver
    E="$(engine_dir)"
    [ -x "$E/bin/wine" ] || die "No hay motor compilado en $E. Ejecutá primero: bash $0 build"
    step "Instalando D3DMetal (Game Porting Toolkit) en el motor"
    trap gptk_unmount EXIT
    if [ -n "$src" ]; then
        if [ -d "$src/redist/lib" ]; then vol="$src"
        elif [ -f "$src" ]; then
            gptk_stale_unmount
            vol="$(attach_ro "$src")"
            if [ -n "$vol" ] && [ -d "$vol" ]; then
                GPTK_OUTER="$vol"; attached=1
            else
                # No se pudo montar: si el disco ya está abierto (por ejemplo desde el Finder), se usa ese.
                vol="$(find_gptk_volume)" \
                    || vol="$(find "$VOLUMES_DIR" -maxdepth 2 -iname 'Evaluation environment for Windows games*.dmg' 2>/dev/null | head -n 1 | xargs -I{} dirname "{}")" \
                    || true
                [ -n "$vol" ] && [ -d "$vol" ] || die "macOS no pudo abrir $(basename "$src"). Expulsá los discos «Game Porting Toolkit» que haya en el Finder y probá de nuevo."
                ok "Uso el disco que ya estaba abierto: $vol"
            fi
        else die "No existe: $src"; fi
    else
        vol="$(find_gptk_volume)" || die "No encontré GPTK. Descargá «Game Porting Toolkit 3» de $GPTK_URL
y ejecutá:  bash $0 gptk ~/Downloads/<Evaluation environment for Windows games 3.0>.dmg"
    fi
    # Desde GPTK 3, el .dmg «Game Porting Toolkit» trae D3DMetal en OTRO .dmg adentro:
    # «Evaluation environment for Windows games 3.0.dmg» (junto a Metal Shader Converter y demás).
    if [ ! -d "$vol/redist/lib/external" ]; then
        local inner
        inner="$(find "$vol" -maxdepth 2 -iname 'Evaluation environment for Windows games*.dmg' 2>/dev/null | head -n 1)"
        if [ -n "$inner" ]; then
            ok "D3DMetal viene en otro disco adentro: $(basename "$inner")"
            vol="$(attach_ro "$inner")"
            [ -n "$vol" ] && [ -d "$vol" ] || die "macOS no pudo abrir $(basename "$inner"). Expulsá los discos «Game Porting Toolkit» que haya en el Finder y probá de nuevo."
            GPTK_INNER="$vol"; attached=1
        fi
    fi
    [ -d "$vol/redist/lib/external" ] || die "En $vol no está redist/lib/external (¿es el DMG correcto?)."
    ok "Origen: $vol"
    # 1) D3DMetal.framework + libd3dshared.dylib -> lib/external (ruta que esperan sus módulos)
    copy_tree "$vol/redist/lib/external" "$E/lib/external"
    ok "lib/external (D3DMetal.framework, libd3dshared.dylib)"
    # 2) Módulos Wine de GPTK: se reemplazan solo los de Direct3D (con respaldo);
    #    cualquier otro módulo que el motor ya tenga se conserva (GPTK 4 trae
    #    copias de módulos propios de Wine que rompen cosas si se pisan).
    bak="$E/lib/.neo-pre-gptk"
    if [ -d "$vol/redist/lib/wine" ]; then
        # Ojo: GPTK 3 trae x86_64-unix/*.so como ENLACES a ../../external/libd3dshared.dylib
        # (la mitad Mac de dxgi/d3d12…). Sin ellos, cualquier programa con DirectX salta a NULL.
        while IFS= read -r rel; do
            rel="${rel#./}"; base="$(basename "$rel")"; dest="$E/lib/wine/$rel"
            if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
                mkdir -p "$(dirname "$dest")" "$bak"
                if [ -L "$vol/redist/lib/wine/$rel" ]; then ln -s "$(readlink "$vol/redist/lib/wine/$rel")" "$dest"
                else cp -p "$vol/redist/lib/wine/$rel" "$dest"; fi
                n_new=$((n_new+1))
                grep -qxF "$rel" "$bak/added.txt" 2>/dev/null || echo "$rel" >> "$bak/added.txt"
            elif is_d3d_module "$base"; then
                if [ ! -e "$bak/wine/$rel" ]; then mkdir -p "$(dirname "$bak/wine/$rel")"; cp -p "$dest" "$bak/wine/$rel"; fi
                # Copia aparte y cambio de nombre: si Steam u otro programa tiene abierto el archivo, no se rompe.
                cp -p "$vol/redist/lib/wine/$rel" "$dest.neo-new" && mv -f "$dest.neo-new" "$dest"; n_rep=$((n_rep+1))
            else
                n_keep=$((n_keep+1))
            fi
        done < <(cd "$vol/redist/lib/wine" && find . \( -type f -o -type l \))
    fi
    gptk_links
    d3d10_split
    metalfx_bridge
    ok "Módulos: $n_rep reemplazados (respaldo en lib/.neo-pre-gptk), $n_new nuevos, $n_keep conservados del motor"
    command -v xattr >/dev/null 2>&1 && xattr -dr com.apple.quarantine "$E/lib/external" 2>/dev/null || true
    [ -d "$E/lib/external/D3DMetal.framework" ] || die "No quedó D3DMetal.framework en $E/lib/external"
    ver=""
    if [ -x /usr/libexec/PlistBuddy ]; then
        ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$E/lib/external/D3DMetal.framework/Resources/Info.plist" 2>/dev/null || true)"
    fi
    if [ -z "$ver" ]; then
        ver="$(sed -n '/CFBundleShortVersionString/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$E/lib/external/D3DMetal.framework/Resources/Info.plist" 2>/dev/null | head -n 1)"
    fi
    echo "${ver:-desconocida}" > "$E/D3DMETAL_VERSION"
    ok "D3DMetal ${ver:-?} instalado"
    [ -n "$attached" ] && gptk_unmount
    trap - EXIT
}

# Mitad Mac de los módulos de D3DMetal: enlaces x86_64-unix/<mod>.so -> ../../external/libd3dshared.dylib
GPTK_UNIX_MODS="atidxx64 d3d10 d3d11 d3d12 dxgi nvapi64 nvngx-on-metalfx nvngx"
gptk_links() {
    local E U m n=0
    E="$(engine_dir)"; U="$E/lib/wine/x86_64-unix"
    [ -f "$E/lib/external/libd3dshared.dylib" ] && [ -f "$E/D3DMETAL_VERSION" -o -d "$E/lib/.neo-pre-gptk" ] || return 0
    mkdir -p "$U"
    for m in $GPTK_UNIX_MODS; do
        if [ ! -e "$U/$m.so" ]; then
            rm -f "$U/$m.so"; ln -s ../../external/libd3dshared.dylib "$U/$m.so"; n=$((n+1))
            grep -qxF "x86_64-unix/$m.so" "$E/lib/.neo-pre-gptk/added.txt" 2>/dev/null || \
                { mkdir -p "$E/lib/.neo-pre-gptk"; echo "x86_64-unix/$m.so" >> "$E/lib/.neo-pre-gptk/added.txt"; }
        fi
    done
    [ "$n" = 0 ] || ok "D3DMetal: $n enlaces x86_64-unix/*.so creados (dxgi.so, d3d12.so…)"
}

# DLSS → MetalFX (GPTK 3): D3DMetal trae nvngx-on-metalfx.dll; con el nombre nvngx.dll (y su
# nvngx.so) los juegos con DLSS escalan con MetalFX cuando se lanza con D3DM_ENABLE_METALFX=1.
metalfx_bridge() {
    local E W b dst f src n=0
    E="$(engine_dir)"; W="$E/lib/wine/x86_64-windows"
    [ -f "$W/nvngx-on-metalfx.dll" ] || return 0
    if [ "$DRY" = 1 ]; then printf '  [dry-run] MetalFX para DLSS (nvngx.dll)\n'; return 0; fi
    if ! cmp -s "$W/nvngx-on-metalfx.dll" "$W/nvngx.dll" 2>/dev/null; then
        cp -p "$W/nvngx-on-metalfx.dll" "$W/nvngx.dll.neo-new" && mv -f "$W/nvngx.dll.neo-new" "$W/nvngx.dll"
        grep -qxF "x86_64-windows/nvngx.dll" "$E/lib/.neo-pre-gptk/added.txt" 2>/dev/null || \
            { mkdir -p "$E/lib/.neo-pre-gptk"; echo "x86_64-windows/nvngx.dll" >> "$E/lib/.neo-pre-gptk/added.txt"; }
    fi
    gptk_links
    for b in "$NEO_ROOT"/bottles/*; do
        dst="$b/drive_c/windows/system32"
        [ -d "$dst" ] || continue
        for f in nvngx nvapi64; do
            src="$W/$f.dll"; [ -f "$src" ] || continue
            cmp -s "$src" "$dst/$f.dll" 2>/dev/null && continue
            [ -f "$dst/$f.dll" ] && [ ! -e "$dst/$f.dll.neo-orig" ] && cp -p "$dst/$f.dll" "$dst/$f.dll.neo-orig"
            cp -p "$src" "$dst/$f.dll.neo-new" && mv -f "$dst/$f.dll.neo-new" "$dst/$f.dll"; n=$((n+1))
        done
    done
    ok "MetalFX para DLSS listo (nvngx.dll de D3DMetal; $n copias en botellas). Se activa con D3DM_ENABLE_METALFX=1"
}

# D3DMetal no implementa D3D10 (DXGID3D10CreateDevice): Direct2D y D3D10 pasan por WineD3D
# (dxgi/d3d11 originales de Wine renombrados dxgw/d3d1w) y D3D11/D3D12 siguen en D3DMetal.
d3d10_split() {
    local E W O BAK tmp b f n=0
    E="$(engine_dir)"; W="$E/lib/wine/x86_64-windows"; O="$E/lib/.neo-pre-gptk/wine/x86_64-windows"
    BAK="$E/lib/.neo-pre-split"
    [ -f "$E/D3DMETAL_VERSION" ] && [ -f "$O/dxgi.dll" ] && [ -f "$O/d3d11.dll" ] || return 0
    if [ "$DRY" = 1 ]; then printf '  [dry-run] D3D10/Direct2D por WineD3D (dxgw.dll, d3d1w.dll)\n'; return 0; fi
    command -v python3 >/dev/null 2>&1 || die "Hace falta python3 para separar D3D10 de D3DMetal."
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-split.XXXXXX")"
    cat > "$tmp/d3d10_split.py" <<'NEOSPLIT'
#!/usr/bin/env python3
"""D3D10/Direct2D por WineD3D y D3D11/D3D12 por D3DMetal (Neo Engine).

D3DMetal (GPTK) no implementa DXGID3D10CreateDevice, que es lo que usa el d3d10core de Wine,
así que Direct2D (y la interfaz del Rockstar Games Launcher) no puede crear dispositivo.
Solución: instalar los dxgi/d3d11 originales de Wine con otro nombre de igual largo
(dxgw.dll, d3d1w.dll) y que d3d10_1/d3d10core usen esos. Los nombres se cambian en el lugar
(misma longitud), solo en cadenas ASCII terminadas en NUL y precedidas de NUL, y se
verifica la cantidad exacta de reemplazos para no tocar nada inesperado.

uso: d3d10_split.py <orig_dir: dxgi/d3d11 de Wine> <wine_dir: lib/wine/x86_64-windows> <respaldo>
"""
import os
import shutil
import sys

RENAMES = {b"dxgi.dll": b"dxgw.dll", b"d3d11.dll": b"d3d1w.dll"}

# archivo destino: (origen, {nombre: reemplazos esperados})
PLAN = {
    "dxgw.dll": ("orig:dxgi.dll", {b"dxgi.dll": 2}),
    "d3d1w.dll": ("orig:d3d11.dll", {b"d3d11.dll": 2, b"dxgi.dll": 1}),
    "d3d10core.dll": ("bak:d3d10core.dll", {b"dxgi.dll": 1, b"d3d11.dll": 1}),
    "d3d10_1.dll": ("bak:d3d10_1.dll", {b"dxgi.dll": 1}),
}


def patch(data, expected):
    out = bytearray(data)
    low = bytes(out).lower()
    for name, want in expected.items():
        new = RENAMES[name]
        assert len(new) == len(name)
        hits = []
        i = -1
        while True:
            i = low.find(name + b"\0", i + 1)
            if i < 0:
                break
            if i == 0 or low[i - 1] == 0:
                hits.append(i)
        if len(hits) != want:
            raise SystemExit("%s: esperaba %d apariciones, hay %d (¿otra versión de Wine?)"
                             % (name.decode(), want, len(hits)))
        for i in hits:
            out[i:i + len(name)] = new
    return bytes(out)


def main():
    orig, wine, bak = sys.argv[1:4]
    if b"Wine builtin DLL" not in open(os.path.join(orig, "dxgi.dll"), "rb").read():
        raise SystemExit("El dxgi.dll de respaldo no es el de Wine")
    os.makedirs(bak, exist_ok=True)
    for name in ("d3d10core.dll", "d3d10_1.dll"):
        src, b = os.path.join(wine, name), os.path.join(bak, name)
        if not os.path.exists(b):
            shutil.copy2(src, b)  # original de Wine, una sola vez
    for dest, (src, expected) in PLAN.items():
        kind, fname = src.split(":")
        path = os.path.join(orig if kind == "orig" else bak, fname)
        data = patch(open(path, "rb").read(), expected)
        tmp = os.path.join(wine, dest + ".neo-tmp")
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, os.path.join(wine, dest))
        print("  %s <- %s" % (dest, fname))
    print("NEO_D3D10_SPLIT_OK")


if __name__ == "__main__":
    main()
NEOSPLIT
    python3 -I "$tmp/d3d10_split.py" "$O" "$W" "$BAK" > "$tmp/out.txt" 2>&1 || { cat "$tmp/out.txt"; rm -rf "$tmp"; die "No pude separar D3D10 de D3DMetal."; }
    grep -q NEO_D3D10_SPLIT_OK "$tmp/out.txt" || { cat "$tmp/out.txt"; rm -rf "$tmp"; die "Separación D3D10 incompleta."; }
    rm -rf "$tmp"
    for b in "$NEO_ROOT"/bottles/*/drive_c/windows/system32; do
        [ -d "$b" ] || continue
        for f in d3d10core d3d10_1 dxgw d3d1w; do
            if [ ! -e "$b/$f.dll" ] || grep -q "Wine builtin DLL" "$b/$f.dll" 2>/dev/null; then cp -p "$W/$f.dll" "$b/$f.dll"; n=$((n+1)); fi
        done
    done
    ok "D3D10/Direct2D por WineD3D (dxgw.dll, d3d1w.dll); D3D11/D3D12 siguen en D3DMetal · $n copias en botellas"
}

d3d10_unsplit() {
    local E W BAK f b
    E="$(engine_dir)"; W="$E/lib/wine/x86_64-windows"; BAK="$E/lib/.neo-pre-split"
    [ -d "$BAK" ] || return 0
    for f in d3d10core d3d10_1; do [ -f "$BAK/$f.dll" ] && cp -p "$BAK/$f.dll" "$W/$f.dll"; done
    rm -f "$W/dxgw.dll" "$W/d3d1w.dll"
    for b in "$NEO_ROOT"/bottles/*/drive_c/windows/system32; do
        [ -d "$b" ] || continue
        for f in d3d10core d3d10_1; do [ -f "$BAK/$f.dll" ] && grep -q "Wine builtin DLL" "$b/$f.dll" 2>/dev/null && cp -p "$BAK/$f.dll" "$b/$f.dll"; done
        rm -f "$b/dxgw.dll" "$b/d3d1w.dll"
    done
    rm -rf "$BAK"
}

gptk_remove() {
    local E bak rel
    E="$(engine_dir)"; bak="$E/lib/.neo-pre-gptk"
    step "Quitando D3DMetal del motor"
    d3d10_unsplit
    rm -rf "$E/lib/external/D3DMetal.framework" "$E/lib/external/libd3dshared.dylib"
    if [ -d "$bak/wine" ]; then
        while IFS= read -r rel; do rel="${rel#./}"; cp -p "$bak/wine/$rel" "$E/lib/wine/$rel"; done < <(cd "$bak/wine" && find . -type f)
    fi
    if [ -f "$bak/added.txt" ]; then
        while IFS= read -r rel; do [ -n "$rel" ] && rm -f "$E/lib/wine/$rel"; done < "$bak/added.txt"
    fi
    rm -rf "$bak"
    rm -f "$E/D3DMETAL_VERSION"
    ok "Motor restaurado a sus módulos originales"
}

# ---------- arreglos del motor ----------
# El CRT de Wine (msvcrt/ucrtbase) deja algunas funciones como "stub": si un
# juego las llama, el proceso aborta con "unimplemented function ...".
# Acá se implementan las que necesita GTA V Enhanced. No dependen del contexto
# de un diff: la función se agrega al final de errno.c y en cada .spec se
# reemplaza la línea exacta del stub (si la fuente ya la trae, no se toca).
FIX_IDS="ucrtbase._strerror_s vulkan.moltenvk d3d10.wined3d kernelbase.cef_inprocess_gpu kernelbase.d3d12core ntdll.dxhook mmdevapi.spatial_downmix d3dmetal.metalfx ntdll.no_pipe2"
FIX_DLLS="ucrtbase msvcr80 msvcr90 msvcr100 msvcr110 msvcr120 msvcr120_app kernelbase ntdll mmdevapi"
FIX_SPECS="ucrtbase|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str)
ucrtbase|@ stub _o__strerror_s|@ cdecl _o__strerror_s(ptr long str) _strerror_s
msvcr80|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str)
msvcr90|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str)
msvcr100|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str)
msvcr110|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str)
msvcr120|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str)
msvcr120_app|@ stub _strerror_s|@ cdecl _strerror_s(ptr long str) msvcr120._strerror_s"

replace_line() {  # archivo vieja nueva -> 0 cambió · 1 ya estaba · 2 no la encontré
    local f="$1" old="$2" new="$3"
    grep -qxF -- "$new" "$f" && return 1
    grep -qxF -- "$old" "$f" || return 2
    awk -v o="$old" -v n="$new" '$0 == o { print n; next } { print }' "$f" > "$f.neo-tmp" && mv "$f.neo-tmp" "$f"
    return 0
}

wine_patch_py() {
    cat <<'NEOKB'
"""Neo Engine: arreglos en la fuente de Wine de CrossOver.

NEO_FIX_CEF_ARGS (kernelbase/process.c): el Social Club (Chromium/CEF) dibuja desde un proceso GPU
aparte dentro de la ventana del proceso navegador; winemac guarda la superficie de cada ventana en
el proceso que la creó, así que ese dibujo se pierde y la ventana queda invisible. Al proceso
navegador de SocialClubHelper.exe y de steamwebhelper.exe (Steam) y EpicWebHelper.exe (Epic Games) se le agregan argumentos para que componga en su propio proceso
y por software.

NEO_FIX_D3D12CORE (kernelbase/loader.c): GTA V Enhanced pide GetModuleHandleA("D3D12Core.dll") y
lee su D3D12SDKVersion (tiene que ser mayor que 610); si no está cargado, corta con
ERR_GFX_D3D_NOD3D12. D3DMetal no carga ningún módulo con ese nombre: se carga uno de reemplazo.

NEO_FIX_DXHOOK (ntdll/loader.c): el overlay del Social Club parchea métodos de D3D12/DXGI y con
D3DMetal no puede ("Failed to hook DirectX12 DLL": el juego se queda en "Initializing"). En los
procesos elegidos, D3D12CreateDevice y CreateDXGIFactory* se resuelven a neo_dxhook.dll, que les
da a los objetos vtables con funciones puente parcheables.

NEO_FIX_SPATIAL_DOWNMIX (mmdevapi/spatialaudio.c): el juego manda todo el sonido por audio espacial
con 16 posiciones; Wine abría un canal por posición sin mezclarlas y en parlantes estéreo se perdía
el canal central (los diálogos). Si el dispositivo tiene menos canales, se mezcla a estéreo.

Uso: python3 -I wine_patches.py RAIZ_DE_LA_FUENTE_DE_WINE
Imprime una línea por arreglo: NEO_KB <id> OK | ALREADY | FAIL <motivo>
"""
import os
import sys

CEF_HELPER = r"""/* NEO_FIX_CEF_ARGS (Neo Engine): Chromium (CEF) dibuja desde un proceso GPU aparte dentro de la
 * ventana del proceso navegador; winemac guarda la superficie de cada ventana en el proceso que la
 * creó, así que ese dibujo se pierde y la ventana queda invisible (inicio de sesión del Rockstar
 * Games Launcher y ventana negra de Steam). Al proceso navegador de SocialClubHelper.exe y de
 * steamwebhelper.exe (Steam) y EpicWebHelper.exe (Epic Games) se le agregan argumentos para que
 * componga en su propio proceso y por software. NEO_SOCIALCLUB_ARGS los reemplaza ("-" lo apaga). */
static WCHAR *neo_cef_cmdline( const WCHAR *app_name, const WCHAR *cmdline )
{
    static const WCHAR default_args[] = L" --in-process-gpu --disable-gpu --disable-gpu-compositing";
    WCHAR env[512], *ret;
    const WCHAR *base, *args = default_args;
    DWORD len;
    SIZE_T n;

    if (!app_name || !cmdline) return NULL;
    base = wcsrchr( app_name, '\\' );
    base = base ? base + 1 : app_name;
    if (wcsicmp( base, L"SocialClubHelper.exe" ) && wcsicmp( base, L"steamwebhelper.exe" ) &&
        wcsicmp( base, L"EpicWebHelper.exe" )) return NULL;
    if (wcsstr( cmdline, L"--type=" )) return NULL;  /* solo el proceso navegador */
    len = GetEnvironmentVariableW( L"NEO_SOCIALCLUB_ARGS", env + 1, ARRAY_SIZE(env) - 1 );
    if (len && len < ARRAY_SIZE(env) - 1)
    {
        if (!wcscmp( env + 1, L"-" )) return NULL;
        env[0] = ' ';
        args = env;
    }
    else if (wcsstr( cmdline, L"--in-process-gpu" )) return NULL;
    n = lstrlenW( cmdline ) + lstrlenW( args ) + 1;
    if (!(ret = RtlAllocateHeap( GetProcessHeap(), 0, n * sizeof(WCHAR) ))) return NULL;
    lstrcpyW( ret, cmdline );
    lstrcatW( ret, args );
    FIXME( "HACK (Neo Engine): %s +%s\n", debugstr_w(base), debugstr_w(args) );
    return ret;
}


"""

CEF_CALL = r"""    /* NEO_FIX_CEF_ARGS */
    {
        WCHAR *neo_cmdline = neo_cef_cmdline( app_name, tidy_cmdline );
        if (neo_cmdline)
        {
            if (tidy_cmdline != cmd_line) HeapFree( GetProcessHeap(), 0, tidy_cmdline );
            tidy_cmdline = neo_cmdline;
        }
    }

"""

D3D12CORE_HELPER = r"""/* NEO_FIX_D3D12CORE (Neo Engine): GTA V Enhanced pide GetModuleHandleA("D3D12Core.dll") y lee su
 * D3D12SDKVersion; en Windows ese módulo lo carga d3d12.dll (Agility SDK), pero D3DMetal no carga
 * ninguno con ese nombre y el juego corta con ERR_GFX_D3D_NOD3D12. Si nadie lo cargó, se carga un
 * reemplazo que solo exporta la versión (system32\neo\neo_d3d12core.dll: otro nombre para
 * que Wine no lo cambie por su d3d12core.dll; o la ruta de NEO_D3D12CORE; "-" lo apaga). */
static HMODULE neo_d3d12core( const WCHAR *name )
{
    WCHAR path[MAX_PATH];
    const WCHAR *base;
    DWORD len;

    if (!name) return NULL;
    base = wcsrchr( name, '\\' );
    base = base ? base + 1 : name;
    if (wcsicmp( base, L"D3D12Core.dll" ) && wcsicmp( base, L"D3D12Core" )) return NULL;
    len = GetEnvironmentVariableW( L"NEO_D3D12CORE", path, ARRAY_SIZE(path) );
    if (len >= ARRAY_SIZE(path)) return NULL;
    if (len)
    {
        if (!wcscmp( path, L"-" )) return NULL;
    }
    else
    {
        len = GetSystemDirectoryW( path, ARRAY_SIZE(path) );
        if (!len || len + 32 >= ARRAY_SIZE(path)) return NULL;
        lstrcatW( path, L"\\neo\\neo_d3d12core.dll" );
    }
    if (GetFileAttributesW( path ) == INVALID_FILE_ATTRIBUTES) return NULL;
    FIXME( "HACK (Neo Engine): %s -> %s\n", debugstr_w(name), debugstr_w(path) );
    return LoadLibraryExW( path, 0, LOAD_WITH_ALTERED_SEARCH_PATH );
}


"""

# Versiones anteriores del mismo arreglo (se sacan antes de aplicar la actual).
LEGACY = {
    "dlls/kernelbase/loader.c": [r"""/* NEO_FIX_D3D12CORE (Neo Engine): GTA V Enhanced pide GetModuleHandleA("D3D12Core.dll") y lee su
 * D3D12SDKVersion; en Windows ese módulo lo carga d3d12.dll (Agility SDK), pero D3DMetal no carga
 * ninguno con ese nombre y el juego corta con ERR_GFX_D3D_NOD3D12. Si nadie lo cargó, se carga un
 * reemplazo que solo exporta la versión (system32\neo\D3D12Core.dll, o la ruta de
 * NEO_D3D12CORE; "-" lo apaga). */
static HMODULE neo_d3d12core( const WCHAR *name )
{
    WCHAR path[MAX_PATH];
    const WCHAR *base;
    DWORD len;

    if (!name) return NULL;
    base = wcsrchr( name, '\\' );
    base = base ? base + 1 : name;
    if (wcsicmp( base, L"D3D12Core.dll" ) && wcsicmp( base, L"D3D12Core" )) return NULL;
    len = GetEnvironmentVariableW( L"NEO_D3D12CORE", path, ARRAY_SIZE(path) );
    if (len >= ARRAY_SIZE(path)) return NULL;
    if (len)
    {
        if (!wcscmp( path, L"-" )) return NULL;
    }
    else
    {
        len = GetSystemDirectoryW( path, ARRAY_SIZE(path) );
        if (!len || len + 20 >= ARRAY_SIZE(path)) return NULL;
        lstrcatW( path, L"\\neo\\D3D12Core.dll" );
    }
    if (GetFileAttributesW( path ) == INVALID_FILE_ATTRIBUTES) return NULL;
    FIXME( "HACK (Neo Engine): %s -> %s\n", debugstr_w(name), debugstr_w(path) );
    return LoadLibraryExW( path, 0, LOAD_WITH_ALTERED_SEARCH_PATH );
}


""", r"""        /* NEO_FIX_D3D12CORE */
        if (status == STATUS_DLL_NOT_FOUND && (ret = neo_d3d12core( name ))) status = STATUS_SUCCESS;
"""],
}

D3D12CORE_CALL = r"""        /* NEO_FIX_D3D12CORE */
        if (status == STATUS_DLL_NOT_FOUND && (ret = neo_d3d12core( name ))) status = STATUS_SUCCESS;
"""


DXHOOK_HELPER = r"""/* NEO_FIX_DXHOOK (Neo Engine): el overlay del Social Club parchea los primeros bytes de métodos de
 * D3D12/DXGI (Present, ExecuteCommandLists, Signal, ResizeBuffers, CreateSwapChain*). Con D3DMetal
 * ese código vive fuera de la memoria que maneja Wine, el parche falla ("Failed to hook DirectX12
 * DLL") y GTA V Enhanced se queda en "Initializing". En los procesos elegidos (NEO_DXHOOK: lista de
 * .exe separada por ';', "*" todos, "-" ninguno; por defecto GTA5_Enhanced.exe) D3D12CreateDevice
 * y CreateDXGIFactory* se resuelven a neo_dxhook.dll (system32), que les da a los objetos una copia
 * de su vtable con funciones puente parcheables. Si neo_dxhook.dll no está, queda el original. */
static BOOL neo_dxhook_enabled(void)
{
    WCHAR list[512];
    const WCHAR *exe = NtCurrentTeb()->Peb->ProcessParameters->ImagePathName.Buffer, *base, *p;
    size_t n;

    if (!get_env( L"NEO_DXHOOK", list, sizeof(list) )) wcscpy( list, L"GTA5_Enhanced.exe" );
    if (!list[0] || !wcscmp( list, L"-" )) return FALSE;
    if (!wcscmp( list, L"*" )) return TRUE;
    if (!exe) return FALSE;
    base = wcsrchr( exe, '\\' );
    base = base ? base + 1 : exe;
    for (p = list; *p; )
    {
        n = 0;
        while (p[n] && p[n] != ';') n++;
        if (n && n == wcslen( base ) && !wcsnicmp( p, base, n )) return TRUE;
        p += n;
        if (*p == ';') p++;
    }
    return FALSE;
}

static FARPROC neo_dxhook_export( HMODULE module, const IMAGE_EXPORT_DIRECTORY *exports, DWORD ordinal,
                                  LPCWSTR load_path, WINE_MODREF *importer, BOOL is_dynamic )
{
    static const char * const names[] = { "D3D12CreateDevice", "CreateDXGIFactory", "CreateDXGIFactory1",
                                          "CreateDXGIFactory2" };
    static int enabled = -1;
    const WORD *ordinals;
    const DWORD *enames;
    const char *dll;
    char forward[64];
    DWORD i;
    unsigned int j;

    if (!exports->Name || !importer) return NULL;
    dll = get_rva( module, exports->Name );
    if (_stricmp( dll, "d3d12.dll" ) && _stricmp( dll, "dxgi.dll" )) return NULL;
    if (enabled == -1) enabled = neo_dxhook_enabled();
    if (!enabled) return NULL;
    ordinals = get_rva( module, exports->AddressOfNameOrdinals );
    enames = get_rva( module, exports->AddressOfNames );
    for (i = 0; i < exports->NumberOfNames; i++)
    {
        if (ordinals[i] != ordinal) continue;
        for (j = 0; j < ARRAY_SIZE(names); j++)
        {
            if (strcmp( get_rva( module, enames[i] ), names[j] )) continue;
            strcpy( forward, "neo_dxhook.Neo_" );
            strcat( forward, names[j] );
            TRACE( "redirecting %s.%s to %s\n", dll, names[j], forward );
            return find_forwarded_export( module, forward, load_path, importer, is_dynamic );
        }
    }
    return NULL;
}


"""

DXHOOK_CALL = r"""    /* NEO_FIX_DXHOOK */
    {
        FARPROC neo_proc = neo_dxhook_export( module, exports, ordinal, load_path, importer, is_dynamic );
        if (neo_proc) return neo_proc;
    }

"""


def insert_helper_before(src, func_line, helper):
    fi = src.index(func_line)
    hi = src.rfind("/*****", 0, fi)
    if hi < 0 or fi - hi > 400:
        hi = fi
    return src[:hi] + helper + src[hi:]


def patch_cef(src):
    func = "BOOL WINAPI DECLSPEC_HOTPATCH CreateProcessInternalW("
    anchor = "    /* Warn if unsupported features are used */\n"
    if src.count(func) != 1 or src.count(anchor) != 1 or src.index(anchor) < src.index(func):
        raise ValueError("no encuentro CreateProcessInternalW o el punto de inserción")
    src = insert_helper_before(src, func, CEF_HELPER)
    ai = src.index(anchor)
    return src[:ai] + CEF_CALL + src[ai:]


def patch_d3d12core(src):
    func = "BOOL WINAPI DECLSPEC_HOTPATCH GetModuleHandleExW("
    anchor = "        status = LdrGetDllHandleEx( ldr_flags, NULL, NULL, &wstr, &ret );\n"
    if src.count(func) != 1 or src.count(anchor) != 1 or src.index(anchor) < src.index(func):
        raise ValueError("no encuentro GetModuleHandleExW o el punto de inserción")
    src = insert_helper_before(src, func, D3D12CORE_HELPER)
    ai = src.index(anchor) + len(anchor)
    return src[:ai] + D3D12CORE_CALL + src[ai:]


def patch_dxhook(src):
    head = "/*************************************************************************\n *\t\tfind_ordinal_export\n"
    anchor = "    if (TRACE_ON(snoop))\n"
    if src.count(head) != 1:
        raise ValueError("no encuentro find_ordinal_export")
    hi = src.index(head)
    ai = src.find(anchor, hi)
    if ai < 0 or src.count(anchor) != 1:
        raise ValueError("no encuentro el punto de inserción en find_ordinal_export")
    src = src[:hi] + DXHOOK_HELPER + src[hi:]
    ai = src.index(anchor)
    return src[:ai] + DXHOOK_CALL + src[ai:]


MIX_FIELD = r"""    BOOL neo_downmix;  /* NEO_FIX_SPATIAL_DOWNMIX: se mezcla a estéreo */
"""

MIX_ACTIVATE = r"""    /* NEO_FIX_SPATIAL_DOWNMIX: si el dispositivo tiene menos canales que las posiciones pedidas, el
     * flujo se abre en estéreo y mix_static_object mezcla cada posición a izquierda y derecha. */
    stream->neo_downmix = FALSE;
    if(stream->stream_fmtex.Format.nChannels > 2){
        WAVEFORMATEX *neo_mix = NULL;
        if(SUCCEEDED(IAudioClient_GetMixFormat(stream->client, &neo_mix)) && neo_mix){
            if(neo_mix->nChannels <= 2){
                stream->neo_downmix = TRUE;
                stream->stream_fmtex.Format.nChannels = 2;
                stream->stream_fmtex.dwChannelMask = SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT;
            }
            CoTaskMemFree(neo_mix);
        }
    }
"""

MIX_HELPER = r"""/* NEO_FIX_SPATIAL_DOWNMIX (Neo Engine): GTA V Enhanced manda todo el sonido por audio espacial con
 * un objeto estático por posición; abierto con un canal por posición, en parlantes estéreo se
 * perdía el canal central y con él los diálogos. Pesos de mezcla estándar: centro y laterales a
 * -3 dB, centro trasero a -6 dB, LFE afuera. */
static void neo_downmix_gains(AudioObjectType type, float *l, float *r)
{
    static const float m3db = 0.70710678f;
    *l = *r = 0.0f;
    switch(type){
    case AudioObjectType_FrontLeft: *l = 1.0f; break;
    case AudioObjectType_FrontRight: *r = 1.0f; break;
    case AudioObjectType_FrontCenter: *l = *r = m3db; break;
    case AudioObjectType_SideLeft:
    case AudioObjectType_BackLeft:
    case AudioObjectType_TopFrontLeft:
    case AudioObjectType_TopBackLeft: *l = m3db; break;
    case AudioObjectType_SideRight:
    case AudioObjectType_BackRight:
    case AudioObjectType_TopFrontRight:
    case AudioObjectType_TopBackRight: *r = m3db; break;
    case AudioObjectType_BackCenter: *l = *r = 0.5f; break;
    default: break;
    }
}

"""

MIX_CALL = r"""    if(stream->neo_downmix){  /* NEO_FIX_SPATIAL_DOWNMIX */
        float gl, gr;
        neo_downmix_gains(object->type, &gl, &gr);
        out = stream->buf;
        for(i = 0; i < stream->update_frames; ++i){
            out[0] += *in * gl;
            out[1] += *in * gr;
            ++in;
            out += 2;
        }
        return;
    }
"""


def patch_downmix(src):
    field = "    UINT32 static_object_map[17];\n"
    act = "            stream->static_object_map);\n"
    func = "static void mix_static_object(SpatialAudioStreamImpl *stream, SpatialAudioObjectImpl *object)\n"
    call = "    if(object->static_idx == ~0 ||\n"
    for a in (field, act, func, call):
        if src.count(a) != 1:
            raise ValueError("no encuentro %r en spatialaudio.c" % a.strip())
    i = src.index(field) + len(field)
    src = src[:i] + MIX_FIELD + src[i:]
    i = src.index(act) + len(act)
    src = src[:i] + MIX_ACTIVATE + src[i:]
    i = src.index(func)
    src = src[:i] + MIX_HELPER + src[i:]
    i = src.index(call)
    return src[:i] + MIX_CALL + src[i:]


# Bloques que inserta la versión actual (para poder sacarlos si falta el respaldo .neo-orig).
CURRENT = {
    "dlls/kernelbase/process.c": [CEF_HELPER, CEF_CALL],
    "dlls/kernelbase/loader.c": [D3D12CORE_HELPER, D3D12CORE_CALL],
    "dlls/ntdll/loader.c": [DXHOOK_HELPER, DXHOOK_CALL],
    "dlls/mmdevapi/spatialaudio.c": [MIX_FIELD, MIX_ACTIVATE, MIX_HELPER, MIX_CALL],
}

PATCHES = [
    ("cef_inprocess_gpu", "dlls/kernelbase/process.c", "NEO_FIX_CEF_ARGS", patch_cef),
    ("d3d12core", "dlls/kernelbase/loader.c", "NEO_FIX_D3D12CORE", patch_d3d12core),
    ("dxhook", "dlls/ntdll/loader.c", "NEO_FIX_DXHOOK", patch_dxhook),
    ("spatial_downmix", "dlls/mmdevapi/spatialaudio.c", "NEO_FIX_SPATIAL_DOWNMIX", patch_downmix),
]


def main(root):
    """Parte siempre del archivo original (guardado como <archivo>.neo-orig la primera vez), así un
    arreglo nuevo o corregido reemplaza al anterior en vez de sumarse."""
    rc = 0
    files = {}
    for pid, rel, mark, fn in PATCHES:
        files.setdefault(rel, []).append((pid, mark, fn))
    for rel, patches in files.items():
        path = os.path.join(root, rel)
        ids = [p[0] for p in patches]
        try:
            with open(path, encoding="utf-8") as f:
                cur = f.read()
            if os.path.exists(path + ".neo-orig"):
                with open(path + ".neo-orig", encoding="utf-8") as f:
                    base = f.read()
            else:
                base = cur
                # Sin respaldo: se sacan los bloques que alguna vez insertó este script
                for old in LEGACY.get(rel, []) + CURRENT.get(rel, []):
                    base = base.replace(old, "")
                if "NEO_FIX_" in base:
                    raise ValueError("el archivo tiene un arreglo Neo que no sé quitar")
                with open(path + ".neo-orig", "w", encoding="utf-8") as f:
                    f.write(base)
            out = base
            for _, _, fn in patches:
                out = fn(out)
            if out == cur:
                for pid in ids:
                    print("NEO_KB %s ALREADY" % pid)
                continue
            with open(path + ".neo-tmp", "w", encoding="utf-8") as f:
                f.write(out)
            os.replace(path + ".neo-tmp", path)
            for pid in ids:
                print("NEO_KB %s OK" % pid)
        except (OSError, ValueError) as e:
            for pid in ids:
                print("NEO_KB %s FAIL %s" % (pid, e))
            rc = 2
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
NEOKB
}

apply_fixes() {
    local W="$1" errno_c dll old new f rc out n=0
    errno_c="$W/dlls/msvcrt/errno.c"
    if [ "$DRY" = 1 ] && [ ! -f "$errno_c" ]; then printf '  [dry-run] arreglos en la fuente: %s\n' "$FIX_IDS"; return 0; fi
    [ -f "$errno_c" ] || die "No encuentro $errno_c"
    if grep -q "NEO_FIX_STRERROR_S" "$errno_c"; then :
    elif grep -q "CDECL _strerror_s(" "$errno_c"; then ok "Esta fuente ya implementa _strerror_s"
    else
        cat >> "$errno_c" <<'NEOFIX'

#if _MSVCR_VER >= 80
/*********************************************************************
 *		_strerror_s	(MSVCR80.@)
 *
 * NEO_FIX_STRERROR_S (Neo Engine): Wine lo deja como stub y GTA V Enhanced
 * lo llama. Escribe "<str>: <mensaje de errno>\n" en el buffer del llamador,
 * o solo el mensaje si str es NULL o vacío (igual formato que _strerror).
 */
int CDECL _strerror_s(char *buffer, size_t nc, const char *str)
{
    int err;
    size_t len;

    if (!MSVCRT_CHECK_PMT(buffer != NULL)) return EINVAL;
    if (!MSVCRT_CHECK_PMT(nc > 0)) return EINVAL;

    err = *_errno();
    if (err < 0 || err > MSVCRT__sys_nerr) err = MSVCRT__sys_nerr;

    len = strlen(MSVCRT__sys_errlist[err]) + 2; /* '\n' y '\0' */
    if (str && *str) len += strlen(str) + 2;    /* ": " */
    if (len > nc)
    {
        buffer[0] = '\0';
        MSVCRT_INVALID_PMT("buffer[nc] is too small", ERANGE);
        return ERANGE;
    }

    if (str && *str)
    {
        strcpy(buffer, str);
        strcat(buffer, ": ");
    }
    else buffer[0] = '\0';
    strcat(buffer, MSVCRT__sys_errlist[err]);
    strcat(buffer, "\n");
    return 0;
}
#endif /* _MSVCR_VER >= 80 */
NEOFIX
        n=$((n+1))
    fi
    while IFS='|' read -r dll old new; do
        [ -n "$dll" ] || continue
        f="$W/dlls/$dll/$dll.spec"
        [ -f "$f" ] || { warn "No existe $f (se omite)"; continue; }
        rc=0; replace_line "$f" "$old" "$new" || rc=$?
        case "$rc" in
            0) n=$((n+1)) ;;
            1) ;;
            *) warn "$dll.spec ya no tiene «${old}»: se deja como está" ;;
        esac
    done <<EOF
$FIX_SPECS
EOF
    # kernelbase, ntdll y mmdevapi: Social Club, D3D12Core, overlay sobre D3DMetal y sonido estéreo
    if [ -f "$W/dlls/kernelbase/process.c" ]; then
        wine_patch_py > "$W/.neo-wine-patches.py"
        out="$(python3 -I "$W/.neo-wine-patches.py" "$W")" || true
        rm -f "$W/.neo-wine-patches.py"
        case "$out" in *FAIL*) die "No pude aplicar los arreglos de Wine:
$out" ;; esac
        n=$((n + $(printf '%s\n' "$out" | grep -c ' OK$' || true)))
    else
        warn "No existe $W/dlls/kernelbase (se omiten los arreglos de Wine)"
    fi
    # pipe2 existe recién desde macOS 27. Con el motor compilado para macOS 15.4 queda como símbolo
    # débil y en cualquier Mac anterior vale NULL: Wine se cae (SIGSEGV, código -11) al crear hilos o
    # procesos. En macOS se usa siempre pipe() + FD_CLOEXEC, que anda en todas las versiones.
    for f in "$W/dlls/ntdll/unix/process.c" "$W/dlls/ntdll/unix/server.c"; do
        [ -f "$f" ] || continue
        if grep -q '^#ifdef HAVE_PIPE2$' "$f"; then
            if [ "$DRY" = 1 ]; then printf '  [dry-run] sin pipe2 en %s\n' "$f"; continue; fi
            sed -i '' 's|^#ifdef HAVE_PIPE2$|#if defined(HAVE_PIPE2) \&\& !defined(__APPLE__)  /* NEO_FIX_PIPE2 */|' "$f"
            n=$((n+1))
        fi
    done
    if [ "$n" -gt 0 ]; then ok "Arreglos aplicados a la fuente: $FIX_IDS ($n cambios)"
    else ok "Arreglos ya presentes en la fuente: $FIX_IDS"; fi
}

install_fixed_dlls() {
    local E BD bak prev dll a src dst n=0
    E="$(engine_dir)"; BD="$(build_dir)"; bak="$E/lib/.neo-pre-fix"; prev="$E/lib/.neo-prev"
    [ -f "$BD/dlls/ucrtbase/x86_64-windows/ucrtbase.dll" ] || die "La compilación no generó ucrtbase.dll (x86_64)."
    rm -rf "$prev"
    for dll in $FIX_DLLS; do
        for a in x86_64-windows i386-windows; do
            src="$BD/dlls/$dll/$a/$dll.dll"; dst="$E/lib/wine/$a/$dll.dll"
            [ -f "$src" ] || { warn "No se generó $dll.dll ($a): se omite"; continue; }
            if [ -f "$dst" ] && [ ! -e "$bak/$a/$dll.dll" ]; then mkdir -p "$bak/$a"; cp -p "$dst" "$bak/$a/$dll.dll"; fi
            # La versión que estaba andando, para volver atrás si la prueba falla.
            if [ -f "$dst" ]; then mkdir -p "$prev/$a"; cp -p "$dst" "$prev/$a/$dll.dll"; fi
            # Copia y renombrado: los procesos de Wine abiertos siguen con el archivo viejo sin romperse.
            cp -p "$src" "$dst.neo-new" && mv -f "$dst.neo-new" "$dst"; n=$((n+1))
        done
    done
    ok "$n DLL instalados en el motor (originales en lib/.neo-pre-fix · D3DMetal intacto)"
    sync_bottle_dlls
}

sync_bottle_dlls() {
    # Cada botella guarda su copia de los DLL de Wine en system32 (64 bits) y syswow64 (32 bits).
    local E dll src dst nb=0 b sub
    E="$(engine_dir)"
    for b in "$NEO_ROOT"/bottles/*; do
        [ -d "$b/drive_c/windows" ] || continue
        for dll in $FIX_DLLS; do
            for sub in "system32:x86_64-windows" "syswow64:i386-windows"; do
                dst="$b/drive_c/windows/${sub%%:*}/$dll.dll"; src="$E/lib/wine/${sub#*:}/$dll.dll"
                [ -f "$dst" ] && [ -f "$src" ] || continue
                # Solo la copia de Wine: un DLL nativo de Microsoft (VC++ Redist) se respeta.
                grep -q "Wine builtin DLL" "$dst" 2>/dev/null || continue
                cp -p "$src" "$dst.neo-new" && mv -f "$dst.neo-new" "$dst"; nb=$((nb+1))
            done
        done
    done
    ok "$nb copias actualizadas en las botellas (los DLL nativos de Microsoft no se tocan)"
}

rollback_fixed_dlls() {
    # Vuelve a los DLL que estaban antes de esta instalación (lib/.neo-prev) en el motor y las botellas.
    local E prev f a n=0
    E="$(engine_dir)"; prev="$E/lib/.neo-prev"
    [ -d "$prev" ] || { warn "No hay copia anterior para volver atrás"; return 1; }
    for f in "$prev"/*/*.dll; do
        [ -f "$f" ] || continue
        a="$(basename "$(dirname "$f")")"
        cp -p "$f" "$E/lib/wine/$a/$(basename "$f").neo-new" && mv -f "$E/lib/wine/$a/$(basename "$f").neo-new" "$E/lib/wine/$a/$(basename "$f")"
        n=$((n+1))
    done
    sync_bottle_dlls
    warn "Volví atrás $n DLL: el motor quedó como estaba antes de este arreglo"
}

ucrt_selftest() {
    # Prueba real: un .exe mínimo carga ucrtbase.dll dentro de Wine y llama _strerror_s.
    local E T b tmp out pid n
    E="$(engine_dir)"; T="$(tools_dir)"
    b="$(ls -d "$NEO_ROOT"/bottles/*/drive_c 2>/dev/null | head -n 1)"; b="${b%/drive_c}"
    [ -n "$b" ] || { warn "No hay botellas: omito la prueba"; return 0; }
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-fix.XXXXXX")"
    cat > "$tmp/t.c" <<'EOF'
#include <windows.h>
#include <stdio.h>
typedef int (__cdecl *strerror_s_fn)(char *, size_t, const char *);
typedef int *(__cdecl *errno_fn)(void);
int main(void)
{
    HMODULE m = LoadLibraryA("ucrtbase.dll");
    strerror_s_fn f; errno_fn e; char buf[128];
    if (!m) { printf("NEO_UCRT_FAIL no carga ucrtbase.dll\n"); return 2; }
    f = (strerror_s_fn)GetProcAddress(m, "_strerror_s");
    e = (errno_fn)GetProcAddress(m, "_errno");
    if (!f || !e) { printf("NEO_UCRT_FAIL falta el export\n"); return 3; }
    *e() = 2;
    if (f(buf, sizeof(buf), "neo") != 0) { printf("NEO_UCRT_FAIL devolvio error\n"); return 4; }
    printf("NEO_UCRT_OK %s", buf);
    return 0;
}
EOF
    if ! "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/neo-ucrt-test.exe" "$tmp/t.c" 2> "$tmp/cc.log"; then
        warn "No pude compilar la prueba ($(head -n 1 "$tmp/cc.log")); el arreglo quedó instalado igual"
        rm -rf "$tmp"; return 0
    fi
    # Con límite de 90 s (macOS no trae timeout): si algo se cuelga, no traba el arreglo.
    ( wine_env; WINEPREFIX="$b" "$E/bin/wine" "$tmp/neo-ucrt-test.exe" > "$tmp/out.txt" 2> "$tmp/run.log" ) &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 90 ]; do sleep 1; n=$((n+1)); done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; echo "NEO_UCRT_FAIL no respondió en 90 s" > "$tmp/out.txt"; fi
    wait "$pid" 2>/dev/null || true
    out="$(tr -d '\r' < "$tmp/out.txt" 2>/dev/null | head -n 1)"
    case "$out" in
        NEO_UCRT_OK*) ok "Prueba en Wine: _strerror_s(\"neo\") → «${out#NEO_UCRT_OK }»" ;;
        *) warn "La prueba en Wine no pasó: ${out:-sin salida} $(grep -m1 -i 'unimplemented\|err:' "$tmp/run.log" 2>/dev/null)"
           rm -rf "$tmp"; return 1 ;;
    esac
    rm -rf "$tmp"
}

d3d12core_standin() {
    # D3D12Core de reemplazo (solo exporta D3D12SDKVersion) para NEO_FIX_D3D12CORE: va al motor
    # (lib/neo) y a system32\neo de cada botella, que es donde lo busca kernelbase. Se llama
    # neo_d3d12core.dll: con el nombre D3D12Core.dll, Wine lo cambia por su propio d3d12core.dll.
    local E T tmp b n=0
    E="$(engine_dir)"; T="$(tools_dir)"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-d3d12core.XXXXXX")"
    cat > "$tmp/d3d12core.c" <<'NEOD3D12CORE'
/* D3D12Core de reemplazo (Neo Engine), instalado como neo_d3d12core.dll.
 * GTA V Enhanced pide GetModuleHandleA("D3D12Core.dll") y lee D3D12SDKVersion: tiene que ser mayor
 * que 610 (en Windows este módulo es el Agility SDK que carga d3d12.dll). D3DMetal no lo carga, así
 * que kernelbase (NEO_FIX_D3D12CORE) carga este, que solo exporta la versión: la misma que pide el
 * juego en su propio export D3D12SDKVersion, o 611 si no la trae. No implementa Direct3D: eso
 * sigue siendo D3DMetal. */
#include <windows.h>

__declspec(dllexport) DWORD D3D12SDKVersion = 611;

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH)
    {
        const DWORD *v = (const DWORD *)GetProcAddress(GetModuleHandleW(NULL), "D3D12SDKVersion");
        if (v && *v > D3D12SDKVersion && *v < 100000) D3D12SDKVersion = *v;
        DisableThreadLibraryCalls(inst);
    }
    return TRUE;
}
NEOD3D12CORE
    "$T/x86_64-w64-mingw32-gcc" -O1 -shared -o "$tmp/neo_d3d12core.dll" "$tmp/d3d12core.c" 2> "$tmp/cc.log" || {
        sed -n '1,5p' "$tmp/cc.log"; rm -rf "$tmp"; die "No pude compilar el D3D12Core.dll de reemplazo."; }
    mkdir -p "$E/lib/neo"
    cp -p "$tmp/neo_d3d12core.dll" "$E/lib/neo/neo_d3d12core.dll.neo-new" && mv -f "$E/lib/neo/neo_d3d12core.dll.neo-new" "$E/lib/neo/neo_d3d12core.dll"
    rm -f "$E/lib/neo/D3D12Core.dll"
    for b in "$NEO_ROOT"/bottles/*; do
        [ -d "$b/drive_c/windows/system32" ] || continue
        d3d12core_to_bottle "$b" && n=$((n+1))
    done
    rm -rf "$tmp"
    ok "D3D12Core de reemplazo (D3D12SDKVersion para GTA V Enhanced) en el motor y en $n botella(s)"
}

d3d12core_to_bottle() {
    local E dst
    E="$(engine_dir)"; dst="$1/drive_c/windows/system32/neo"
    [ -f "$E/lib/neo/neo_d3d12core.dll" ] || return 1
    mkdir -p "$dst"
    rm -f "$dst/D3D12Core.dll"
    cp -p "$E/lib/neo/neo_d3d12core.dll" "$dst/neo_d3d12core.dll.neo-new" && mv -f "$dst/neo_d3d12core.dll.neo-new" "$dst/neo_d3d12core.dll"
}

dxhook_install() {
    # neo_dxhook.dll para NEO_FIX_DXHOOK: va al motor (lib/neo) y a system32 de cada botella, donde
    # lo busca ntdll cuando GTA V Enhanced pide D3D12CreateDevice o CreateDXGIFactory*.
    local E T tmp b n=0
    E="$(engine_dir)"; T="$(tools_dir)"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-dxhook.XXXXXX")"
    cat > "$tmp/neo_dxhook.c" <<'NEODXHOOK'
/* neo_dxhook.dll (Neo Engine)
 *
 * El Social Club engancha su overlay dentro del juego parcheando los primeros bytes de métodos de
 * D3D12 y DXGI (CreateSwapChain*, ExecuteCommandLists, Signal, Present, ResizeBuffers). En D3DMetal
 * esos métodos viven fuera de la memoria que maneja Wine, el parche falla ("Failed to hook
 * DirectX12 DLL") y GTA V Enhanced se queda en "Initializing".
 *
 * Wine (NEO_FIX_DXHOOK en ntdll) resuelve D3D12CreateDevice y CreateDXGIFactory* a las funciones
 * Neo_* de este DLL en los procesos elegidos. Cada dispositivo, cola de comandos, fábrica y swap
 * chain recibe una copia de su vtable donde los métodos públicos pasan por funciones puente
 * propias (mov rax, destino; jmp rax) que sí se pueden parchear. La copia conserva los dos punteros
 * anteriores a la vtable y los métodos privados que siguen a los públicos: D3DMetal los usa.
 * El objeto sigue siendo el mismo; solo cambia el puntero a su vtable.
 */
#include <windows.h>
#include <string.h>

#define EXTRA_SLOTS 256
#define MAX_CLASSES 512
#define TRAMP_SIZE 32

enum kind { K_DEVICE, K_QUEUE, K_FACTORY, K_SWAPCHAIN };

/* Huecos en la vtable (contados desde IUnknown) según los encabezados de Wine. */
#define SLOT_DEVICE_CREATECOMMANDQUEUE 8
#define SLOT_DEVICE9_CREATECOMMANDQUEUE1 75
#define SLOT_FACTORY_CREATESWAPCHAIN 10
#define SLOT_FACTORY2_CREATESWAPCHAINFORHWND 15
#define SLOT_FACTORY2_CREATESWAPCHAINFORCOREWINDOW 16
#define SLOT_FACTORY2_CREATESWAPCHAINFORCOMPOSITION 24

struct level
{
    GUID iid;
    int slots;  /* métodos públicos hasta esta interfaz inclusive */
};

static const struct level device_levels[] =
{
    {{0x517f8718,0xaa66,0x49f9,{0xb0,0x2b,0xa7,0xab,0x89,0xc0,0x60,0x31}}, 79}, /* ID3D12Device10 */
    {{0x4c80e962,0xf032,0x4f60,{0xbc,0x9e,0xeb,0xc2,0xcf,0xa1,0xd8,0x3c}}, 76}, /* ID3D12Device9 */
    {{0x9218e6bb,0xf944,0x4f7e,{0xa7,0x5c,0xb1,0xb2,0xc7,0xb7,0x01,0xf3}}, 73}, /* ID3D12Device8 */
    {{0x5c014b53,0x68a1,0x4b9b,{0x8b,0xd1,0xdd,0x60,0x46,0xb9,0x35,0x8b}}, 68}, /* ID3D12Device7 */
    {{0xc70b221b,0x40e4,0x4a17,{0x89,0xaf,0x02,0x5a,0x07,0x27,0xa6,0xdc}}, 66}, /* ID3D12Device6 */
    {{0x8b4f173b,0x2fea,0x4b80,{0x8f,0x58,0x43,0x07,0x19,0x1a,0xb9,0x5d}}, 65}, /* ID3D12Device5 */
    {{0xe865df17,0xa9ee,0x46f9,{0xa4,0x63,0x30,0x98,0x31,0x5a,0xa2,0xe5}}, 57}, /* ID3D12Device4 */
    {{0x81dadc15,0x2bad,0x4392,{0x93,0xc5,0x10,0x13,0x45,0xc4,0xaa,0x98}}, 51}, /* ID3D12Device3 */
    {{0x30baa41e,0xb15b,0x475c,{0xa0,0xbb,0x1a,0xf5,0xc5,0xb6,0x43,0x28}}, 48}, /* ID3D12Device2 */
    {{0x77acce80,0x638e,0x4e65,{0x88,0x95,0xc1,0xf2,0x33,0x86,0x86,0x3e}}, 47}, /* ID3D12Device1 */
    {{0x189819f1,0x1db6,0x4b57,{0xbe,0x54,0x18,0x21,0x33,0x9b,0x85,0xf7}}, 44}, /* ID3D12Device */
};

static const struct level queue_levels[] =
{
    {{0x0ec870a6,0x5d7e,0x4c22,{0x8c,0xfc,0x5b,0xaa,0xe0,0x76,0x16,0xed}}, 19}, /* ID3D12CommandQueue */
};

static const struct level factory_levels[] =
{
    {{0xa4966eed,0x76db,0x44da,{0x84,0xc1,0xee,0x9a,0x7a,0xfb,0x20,0xa8}}, 32}, /* IDXGIFactory7 */
    {{0xc1b6694f,0xff09,0x44a9,{0xb0,0x3c,0x77,0x90,0x0a,0x0a,0x1d,0x17}}, 30}, /* IDXGIFactory6 */
    {{0x7632e1f5,0xee65,0x4dca,{0x87,0xfd,0x84,0xcd,0x75,0xf8,0x83,0x8d}}, 29}, /* IDXGIFactory5 */
    {{0x1bc6ea02,0xef36,0x464f,{0xbf,0x0c,0x21,0xca,0x39,0xe5,0x16,0x8a}}, 28}, /* IDXGIFactory4 */
    {{0x25483823,0xcd46,0x4c7d,{0x86,0xca,0x47,0xaa,0x95,0xb8,0x37,0xbd}}, 26}, /* IDXGIFactory3 */
    {{0x50c83a1c,0xe072,0x4c48,{0x87,0xb0,0x36,0x30,0xfa,0x36,0xa6,0xd0}}, 25}, /* IDXGIFactory2 */
    {{0x770aae78,0xf26f,0x4dba,{0xa8,0x29,0x25,0x3c,0x83,0xd1,0xb3,0x87}}, 14}, /* IDXGIFactory1 */
    {{0x7b7166ec,0x21c7,0x44ae,{0xb2,0x1a,0xc9,0xae,0x32,0x1a,0xe3,0x69}}, 12}, /* IDXGIFactory */
};

static const struct level swapchain_levels[] =
{
    {{0x3d585d5a,0xbd4a,0x489e,{0xb1,0xf4,0x3d,0xbc,0xb6,0x45,0x2f,0xfb}}, 41}, /* IDXGISwapChain4 */
    {{0x94d99bdb,0xf1f8,0x4ab0,{0xb2,0x36,0x7d,0xa0,0x17,0x0e,0xda,0xb1}}, 40}, /* IDXGISwapChain3 */
    {{0xa8be2ac4,0x199f,0x4946,{0xb3,0x31,0x79,0x59,0x9f,0xb9,0x8d,0xe7}}, 36}, /* IDXGISwapChain2 */
    {{0x790a45f7,0x0d42,0x4876,{0x98,0x3a,0x0a,0x55,0xcf,0xe6,0xf4,0xaa}}, 29}, /* IDXGISwapChain1 */
    {{0x310d36a0,0xd2e7,0x4c0a,{0xaa,0x04,0x6a,0x9d,0x23,0xb8,0x88,0x6a}}, 18}, /* IDXGISwapChain */
};

struct vt_class
{
    void **orig;    /* vtable original de D3DMetal */
    void **copy;    /* nuestra copia (apunta al primer método) */
    int slots;      /* métodos públicos con función puente o envoltorio */
    int kind;
};

static struct vt_class classes[MAX_CLASSES];
static int nclasses;
static CRITICAL_SECTION cs;
static unsigned char *tramp_page;
static SIZE_T tramp_used, tramp_size;

typedef HRESULT (WINAPI *qi_fn)(void *, const GUID *, void **);
typedef ULONG (WINAPI *release_fn)(void *);

static void dbg(const char *msg, const void *obj, int a, int b)
{
    char buf[200];
    wsprintfA(buf, "neo_dxhook: %s %p (%d, %d)\n", msg, obj, a, b);
    OutputDebugStringA(buf);
}

static void *make_tramp(void *target)
{
    unsigned char *p;

    if (!tramp_page || tramp_used + TRAMP_SIZE > tramp_size)
    {
        tramp_size = 64 * 1024;
        tramp_used = 0;
        tramp_page = VirtualAlloc(NULL, tramp_size, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
        if (!tramp_page) return NULL;
    }
    p = tramp_page + tramp_used;
    tramp_used += TRAMP_SIZE;
    p[0] = 0x48; p[1] = 0xb8;                 /* mov rax, imm64 */
    memcpy(p + 2, &target, sizeof(target));
    p[10] = 0xff; p[11] = 0xe0;               /* jmp rax */
    memset(p + 12, 0x90, TRAMP_SIZE - 12);    /* relleno (nop) por si un gancho copia más bytes */
    FlushInstructionCache(GetCurrentProcess(), p, TRAMP_SIZE);
    return p;
}

static int public_slots(void *obj, const struct level *levels, int count)
{
    qi_fn qi = (qi_fn)(*(void ***)obj)[0];
    int i;

    for (i = 0; i < count; i++)
    {
        void *p = NULL;
        if (SUCCEEDED(qi(obj, &levels[i].iid, &p)) && p)
        {
            int same = (p == obj);
            ((release_fn)(*(void ***)p)[2])(p);
            if (same) return levels[i].slots;
        }
    }
    return levels[count - 1].slots;
}

static struct vt_class *class_of(void **vt)
{
    int i;
    for (i = 0; i < nclasses; i++)
        if (classes[i].copy == vt || classes[i].orig == vt) return &classes[i];
    return NULL;
}

/* Método original de la clase del objeto (aunque ya tenga nuestra vtable). */
static void *orig_method(void *obj, int slot)
{
    void **vt = *(void ***)obj;
    struct vt_class *c;
    void *ret;

    EnterCriticalSection(&cs);
    c = class_of(vt);
    ret = (c && c->copy == vt) ? c->orig[slot] : vt[slot];
    LeaveCriticalSection(&cs);
    return ret;
}

static void patch(void *obj, int kind);

static HRESULT WINAPI w_CreateCommandQueue(void *dev, const void *desc, const GUID *riid, void **queue)
{
    HRESULT (WINAPI *f)(void *, const void *, const GUID *, void **) = orig_method(dev, SLOT_DEVICE_CREATECOMMANDQUEUE);
    HRESULT hr = f(dev, desc, riid, queue);
    if (SUCCEEDED(hr) && queue && *queue) patch(*queue, K_QUEUE);
    return hr;
}

static HRESULT WINAPI w_CreateCommandQueue1(void *dev, const void *desc, const GUID *creator, const GUID *riid, void **queue)
{
    HRESULT (WINAPI *f)(void *, const void *, const GUID *, const GUID *, void **) = orig_method(dev, SLOT_DEVICE9_CREATECOMMANDQUEUE1);
    HRESULT hr = f(dev, desc, creator, riid, queue);
    if (SUCCEEDED(hr) && queue && *queue) patch(*queue, K_QUEUE);
    return hr;
}

static HRESULT WINAPI w_CreateSwapChain(void *fac, void *device, void *desc, void **swapchain)
{
    HRESULT (WINAPI *f)(void *, void *, void *, void **) = orig_method(fac, SLOT_FACTORY_CREATESWAPCHAIN);
    HRESULT hr = f(fac, device, desc, swapchain);
    if (SUCCEEDED(hr) && swapchain && *swapchain) patch(*swapchain, K_SWAPCHAIN);
    return hr;
}

static HRESULT WINAPI w_CreateSwapChainForHwnd(void *fac, void *device, HWND hwnd, const void *desc,
                                               const void *fullscreen, void *output, void **swapchain)
{
    HRESULT (WINAPI *f)(void *, void *, HWND, const void *, const void *, void *, void **) =
        orig_method(fac, SLOT_FACTORY2_CREATESWAPCHAINFORHWND);
    HRESULT hr = f(fac, device, hwnd, desc, fullscreen, output, swapchain);
    if (SUCCEEDED(hr) && swapchain && *swapchain) patch(*swapchain, K_SWAPCHAIN);
    return hr;
}

static HRESULT WINAPI w_CreateSwapChainForCoreWindow(void *fac, void *device, void *window, const void *desc,
                                                     void *output, void **swapchain)
{
    HRESULT (WINAPI *f)(void *, void *, void *, const void *, void *, void **) =
        orig_method(fac, SLOT_FACTORY2_CREATESWAPCHAINFORCOREWINDOW);
    HRESULT hr = f(fac, device, window, desc, output, swapchain);
    if (SUCCEEDED(hr) && swapchain && *swapchain) patch(*swapchain, K_SWAPCHAIN);
    return hr;
}

static HRESULT WINAPI w_CreateSwapChainForComposition(void *fac, void *device, const void *desc,
                                                      void *output, void **swapchain)
{
    HRESULT (WINAPI *f)(void *, void *, const void *, void *, void **) =
        orig_method(fac, SLOT_FACTORY2_CREATESWAPCHAINFORCOMPOSITION);
    HRESULT hr = f(fac, device, desc, output, swapchain);
    if (SUCCEEDED(hr) && swapchain && *swapchain) patch(*swapchain, K_SWAPCHAIN);
    return hr;
}

static void *wrapper_for(int kind, int slot, int slots)
{
    if (kind == K_DEVICE)
    {
        if (slot == SLOT_DEVICE_CREATECOMMANDQUEUE) return w_CreateCommandQueue;
        if (slot == SLOT_DEVICE9_CREATECOMMANDQUEUE1 && slots > SLOT_DEVICE9_CREATECOMMANDQUEUE1) return w_CreateCommandQueue1;
    }
    else if (kind == K_FACTORY)
    {
        if (slot == SLOT_FACTORY_CREATESWAPCHAIN) return w_CreateSwapChain;
        if (slots >= 25)
        {
            if (slot == SLOT_FACTORY2_CREATESWAPCHAINFORHWND) return w_CreateSwapChainForHwnd;
            if (slot == SLOT_FACTORY2_CREATESWAPCHAINFORCOREWINDOW) return w_CreateSwapChainForCoreWindow;
            if (slot == SLOT_FACTORY2_CREATESWAPCHAINFORCOMPOSITION) return w_CreateSwapChainForComposition;
        }
    }
    return NULL;
}

static void patch(void *obj, int kind)
{
    void **vt, **base, **copy;
    struct vt_class *c;
    int slots, extra, i;

    if (!obj) return;
    EnterCriticalSection(&cs);
    vt = *(void ***)obj;
    if ((c = class_of(vt)))
    {
        if (c->orig == vt) *(void ***)obj = c->copy;
        goto done;
    }
    if (nclasses >= MAX_CLASSES || IsBadReadPtr(vt - 2, 2 * sizeof(void *))) goto done;

    switch (kind)
    {
    case K_DEVICE: slots = public_slots(obj, device_levels, ARRAYSIZE(device_levels)); break;
    case K_QUEUE: slots = public_slots(obj, queue_levels, ARRAYSIZE(queue_levels)); break;
    case K_FACTORY: slots = public_slots(obj, factory_levels, ARRAYSIZE(factory_levels)); break;
    default: slots = public_slots(obj, swapchain_levels, ARRAYSIZE(swapchain_levels)); break;
    }
    if (IsBadReadPtr(vt, slots * sizeof(void *))) goto done;
    for (extra = 0; extra < EXTRA_SLOTS; extra++)
        if (IsBadReadPtr(vt + slots + extra, sizeof(void *))) break;

    base = VirtualAlloc(NULL, (2 + slots + extra) * sizeof(void *), MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!base) goto done;
    memcpy(base, vt - 2, (2 + slots + extra) * sizeof(void *));
    copy = base + 2;
    for (i = 0; i < slots; i++)
    {
        /* También los envoltorios pasan por una función puente: el overlay parchea código conocido. */
        void *w = wrapper_for(kind, i, slots), *t;
        if (!w && !copy[i]) continue;
        if ((t = make_tramp(w ? w : vt[i]))) copy[i] = t;
        else if (w) copy[i] = w;
    }
    classes[nclasses].orig = vt;
    classes[nclasses].copy = copy;
    classes[nclasses].slots = slots;
    classes[nclasses].kind = kind;
    nclasses++;
    *(void ***)obj = copy;
    dbg(kind == K_DEVICE ? "device" : kind == K_QUEUE ? "queue" : kind == K_FACTORY ? "factory" : "swapchain",
        obj, slots, extra);
done:
    LeaveCriticalSection(&cs);
}

/* Export original, leyendo la tabla de exports a mano (GetProcAddress nos devolvería a nosotros). */
static void *orig_export(const char *dll, const char *name)
{
    HMODULE m = GetModuleHandleA(dll);
    IMAGE_NT_HEADERS *nt;
    IMAGE_EXPORT_DIRECTORY *ed;
    DWORD rva, size, i, *names, *funcs;
    WORD *ords;

    if (!m) m = LoadLibraryA(dll);
    if (!m) return NULL;
    nt = (IMAGE_NT_HEADERS *)((char *)m + ((IMAGE_DOS_HEADER *)m)->e_lfanew);
    rva = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT].VirtualAddress;
    size = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT].Size;
    if (!rva) return NULL;
    ed = (IMAGE_EXPORT_DIRECTORY *)((char *)m + rva);
    names = (DWORD *)((char *)m + ed->AddressOfNames);
    funcs = (DWORD *)((char *)m + ed->AddressOfFunctions);
    ords = (WORD *)((char *)m + ed->AddressOfNameOrdinals);
    for (i = 0; i < ed->NumberOfNames; i++)
    {
        if (strcmp((char *)m + names[i], name)) continue;
        if (funcs[ords[i]] >= rva && funcs[ords[i]] < rva + size) return NULL;  /* reenviado */
        return (char *)m + funcs[ords[i]];
    }
    return NULL;
}

__declspec(dllexport) HRESULT WINAPI Neo_D3D12CreateDevice(void *adapter, int level, const GUID *riid, void **device)
{
    static HRESULT (WINAPI *f)(void *, int, const GUID *, void **);
    HRESULT hr;

    if (!f && !(f = orig_export("d3d12.dll", "D3D12CreateDevice"))) return E_FAIL;
    hr = f(adapter, level, riid, device);
    if (SUCCEEDED(hr) && device && *device) patch(*device, K_DEVICE);
    return hr;
}

__declspec(dllexport) HRESULT WINAPI Neo_CreateDXGIFactory(const GUID *riid, void **factory)
{
    static HRESULT (WINAPI *f)(const GUID *, void **);
    HRESULT hr;

    if (!f && !(f = orig_export("dxgi.dll", "CreateDXGIFactory"))) return E_FAIL;
    hr = f(riid, factory);
    if (SUCCEEDED(hr) && factory && *factory) patch(*factory, K_FACTORY);
    return hr;
}

__declspec(dllexport) HRESULT WINAPI Neo_CreateDXGIFactory1(const GUID *riid, void **factory)
{
    static HRESULT (WINAPI *f)(const GUID *, void **);
    HRESULT hr;

    if (!f && !(f = orig_export("dxgi.dll", "CreateDXGIFactory1"))) return E_FAIL;
    hr = f(riid, factory);
    if (SUCCEEDED(hr) && factory && *factory) patch(*factory, K_FACTORY);
    return hr;
}

__declspec(dllexport) HRESULT WINAPI Neo_CreateDXGIFactory2(UINT flags, const GUID *riid, void **factory)
{
    static HRESULT (WINAPI *f)(UINT, const GUID *, void **);
    HRESULT hr;

    if (!f && !(f = orig_export("dxgi.dll", "CreateDXGIFactory2"))) return E_FAIL;
    hr = f(flags, riid, factory);
    if (SUCCEEDED(hr) && factory && *factory) patch(*factory, K_FACTORY);
    return hr;
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH)
    {
        InitializeCriticalSection(&cs);
        DisableThreadLibraryCalls(inst);
    }
    return TRUE;
}
NEODXHOOK
    "$T/x86_64-w64-mingw32-gcc" -O2 -shared -o "$tmp/neo_dxhook.dll" "$tmp/neo_dxhook.c" -luser32 2> "$tmp/cc.log" || {
        sed -n '1,5p' "$tmp/cc.log"; rm -rf "$tmp"; die "No pude compilar neo_dxhook.dll."; }
    mkdir -p "$E/lib/neo"
    cp -p "$tmp/neo_dxhook.dll" "$E/lib/neo/neo_dxhook.dll.neo-new" && mv -f "$E/lib/neo/neo_dxhook.dll.neo-new" "$E/lib/neo/neo_dxhook.dll"
    for b in "$NEO_ROOT"/bottles/*; do
        [ -d "$b/drive_c/windows/system32" ] || continue
        neo_files_to_bottle "$b" && n=$((n+1))
    done
    rm -rf "$tmp"
    ok "neo_dxhook.dll (overlay del Social Club sobre D3DMetal) en el motor y en $n botella(s)"
}

neo_files_to_bottle() {
    # Los DLL propios del motor que tienen que estar dentro de cada botella.
    local E
    E="$(engine_dir)"
    d3d12core_to_bottle "$1" || true
    [ -f "$E/lib/neo/neo_dxhook.dll" ] || return 1
    cp -p "$E/lib/neo/neo_dxhook.dll" "$1/drive_c/windows/system32/neo_dxhook.dll.neo-new" &&
        mv -f "$1/drive_c/windows/system32/neo_dxhook.dll.neo-new" "$1/drive_c/windows/system32/neo_dxhook.dll"
}

dxhook_selftest() {
    # Prueba real con D3DMetal: dispositivo, cola, fábrica y swap chain pasan por neo_dxhook.dll.
    local E T b tmp out pid n
    E="$(engine_dir)"; T="$(tools_dir)"
    b="$(ls -d "$NEO_ROOT"/bottles/*/drive_c 2>/dev/null | head -n 1)"; b="${b%/drive_c}"
    [ -n "$b" ] || { warn "No hay botellas: omito la prueba del overlay"; return 0; }
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-dxhook-test.XXXXXX")"
    cat > "$tmp/test.c" <<'NEODXTEST'
/* Prueba del arreglo NEO_FIX_DXHOOK con D3DMetal de verdad: pide D3D12CreateDevice y
 * CreateDXGIFactory2 como el juego y el Social Club, crea dispositivo, cola y swap chain, y revisa
 * que los métodos que parchea el overlay (ExecuteCommandLists, Signal, Present, ResizeBuffers,
 * CreateSwapChainForHwnd) pasen por funciones puente ejecutables y que todo siga funcionando. */
#include <windows.h>
#include <stdio.h>
#include <string.h>

static const GUID IID_ID3D12Device_ = {0x189819f1,0x1db6,0x4b57,{0xbe,0x54,0x18,0x21,0x33,0x9b,0x85,0xf7}};
static const GUID IID_ID3D12CommandQueue_ = {0x0ec870a6,0x5d7e,0x4c22,{0x8c,0xfc,0x5b,0xaa,0xe0,0x76,0x16,0xed}};
static const GUID IID_IDXGIFactory2_ = {0x50c83a1c,0xe072,0x4c48,{0x87,0xb0,0x36,0x30,0xfa,0x36,0xa6,0xd0}};

typedef HRESULT (WINAPI *create_device_fn)(void *, int, const GUID *, void **);
typedef HRESULT (WINAPI *create_factory2_fn)(UINT, const GUID *, void **);
typedef ULONG (WINAPI *release_fn)(void *);

static int fails;

static const char *module_of(const void *addr)
{
    static char path[MAX_PATH];
    HMODULE m = NULL;
    const char *p;
    path[0] = 0;
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            addr, &m) || !GetModuleFileNameA(m, path, MAX_PATH))
        return "?";
    p = strrchr(path, '\\');
    return p ? p + 1 : path;
}

/* Lo que mira el overlay antes de parchear: memoria ejecutable y primera instrucción. */
static void check_slot(const char *what, void *obj, int slot)
{
    unsigned char *code = (*(unsigned char ***)obj)[slot];
    MEMORY_BASIC_INFORMATION mbi;
    int exec = VirtualQuery(code, &mbi, sizeof(mbi)) && mbi.State == MEM_COMMIT &&
               (mbi.Protect & (PAGE_EXECUTE | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY));
    int tramp = code[0] == 0x48 && code[1] == 0xb8 && code[10] == 0xff && code[11] == 0xe0;
    int wrapper = !strcmp(module_of(code), "neo_dxhook.dll");
    if (!exec || !(tramp || wrapper))
    {
        printf("NEO_DXHOOK_FAIL %s (hueco %d): ejecutable=%d puente=%d envoltorio=%d en %s\n", what, slot, exec, tramp,
               wrapper, module_of(code));
        fails++;
    }
}

static LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcA(h, m, w, l); }

int main(void)
{
    HMODULE d3d12 = LoadLibraryA("d3d12.dll"), dxgi = LoadLibraryA("dxgi.dll");
    create_device_fn create_device;
    create_factory2_fn create_factory;
    void *device = NULL, *queue = NULL, *factory = NULL, *swapchain = NULL;
    unsigned int qdesc[4] = {0, 0, 0, 0};                   /* D3D12_COMMAND_QUEUE_DESC: directa */
    unsigned int sdesc[12] = {64, 64, 28, 0, 1, 0, 0x20, 2, 0, 4, 0, 0}; /* DXGI_SWAP_CHAIN_DESC1 */
    WNDCLASSA wc;
    HWND hwnd;
    HRESULT hr;

    if (!d3d12 || !dxgi) { printf("NEO_DXHOOK_FAIL no cargan d3d12.dll/dxgi.dll\n"); return 2; }
    create_device = (create_device_fn)GetProcAddress(d3d12, "D3D12CreateDevice");
    create_factory = (create_factory2_fn)GetProcAddress(dxgi, "CreateDXGIFactory2");
    if (!create_device || !create_factory) { printf("NEO_DXHOOK_FAIL faltan exports\n"); return 2; }
    if (strcmp(module_of((void *)create_device), "neo_dxhook.dll") || strcmp(module_of((void *)create_factory), "neo_dxhook.dll"))
    {
        printf("NEO_DXHOOK_FAIL D3D12CreateDevice viene de %s (esperaba neo_dxhook.dll)\n", module_of((void *)create_device));
        return 3;
    }

    if (FAILED(hr = create_device(NULL, 0xb000, &IID_ID3D12Device_, &device)))
    { printf("NEO_DXHOOK_FAIL D3D12CreateDevice %#lx\n", hr); return 4; }
    hr = ((HRESULT (WINAPI *)(void *, const void *, const GUID *, void **))(*(void ***)device)[8])(device, qdesc, &IID_ID3D12CommandQueue_, &queue);
    if (FAILED(hr)) { printf("NEO_DXHOOK_FAIL CreateCommandQueue %#lx\n", hr); return 5; }
    if (FAILED(hr = create_factory(0, &IID_IDXGIFactory2_, &factory)))
    { printf("NEO_DXHOOK_FAIL CreateDXGIFactory2 %#lx\n", hr); return 6; }

    memset(&wc, 0, sizeof(wc));
    wc.lpfnWndProc = wndproc;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "neo_dxhook_test";
    RegisterClassA(&wc);
    hwnd = CreateWindowA("neo_dxhook_test", "neo", WS_OVERLAPPEDWINDOW, 0, 0, 64, 64, NULL, NULL, wc.hInstance, NULL);
    hr = ((HRESULT (WINAPI *)(void *, void *, HWND, const void *, const void *, void *, void **))(*(void ***)factory)[15])(
            factory, queue, hwnd, sdesc, NULL, NULL, &swapchain);
    if (FAILED(hr)) { printf("NEO_DXHOOK_FAIL CreateSwapChainForHwnd %#lx\n", hr); return 7; }

    check_slot("Device::CreateCommandQueue", device, 8);
    check_slot("CommandQueue::ExecuteCommandLists", queue, 10);
    check_slot("CommandQueue::Signal", queue, 14);
    check_slot("Factory::CreateSwapChainForHwnd", factory, 15);
    check_slot("SwapChain::Present", swapchain, 8);
    check_slot("SwapChain::ResizeBuffers", swapchain, 13);

    hr = ((HRESULT (WINAPI *)(void *, UINT, UINT))(*(void ***)swapchain)[8])(swapchain, 0, 0);
    if (FAILED(hr)) { printf("NEO_DXHOOK_FAIL Present %#lx\n", hr); fails++; }

    ((release_fn)(*(void ***)swapchain)[2])(swapchain);
    ((release_fn)(*(void ***)factory)[2])(factory);
    ((release_fn)(*(void ***)queue)[2])(queue);
    ((release_fn)(*(void ***)device)[2])(device);
    DestroyWindow(hwnd);

    if (fails) return 8;
    printf("NEO_DXHOOK_OK dispositivo, cola, fábrica y swap chain pasan por neo_dxhook.dll; Present responde\n");
    return 0;
}
NEODXTEST
    if ! "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/neo-dxhook-test.exe" "$tmp/test.c" -luser32 2> "$tmp/cc.log"; then
        warn "No pude compilar la prueba del overlay ($(head -n 1 "$tmp/cc.log")); el arreglo quedó instalado igual"
        rm -rf "$tmp"; return 0
    fi
    # Sin WINEMSYNC: las otras pruebas dejan abierto un wineserver sin msync y no se pueden mezclar.
    ( wine_env; export WINEPREFIX="$b" ROSETTA_ADVERTISE_AVX=1 WINEDLLOVERRIDES="dxgi,d3d11,d3d12=b" \
          NEO_DXHOOK="neo-dxhook-test.exe" WINEDEBUG="${NEO_DXHOOK_DEBUG:-err+all,warn+seh}"
      exec "$E/bin/wine" "$tmp/neo-dxhook-test.exe" ) > "$tmp/out.txt" 2> "$tmp/run.log" &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 120 ]; do sleep 1; n=$((n+1)); done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; echo "NEO_DXHOOK_FAIL no respondió en 120 s" >> "$tmp/out.txt"; fi
    wait "$pid" 2>/dev/null || true
    out="$(tr -d '\r' < "$tmp/out.txt" 2>/dev/null | grep "NEO_DXHOOK" | head -n 3 || true)"
    case "$out" in
        NEO_DXHOOK_OK*) ok "Prueba en Wine: ${out#NEO_DXHOOK_OK }" ;;
        *) warn "La prueba del overlay no pasó: ${out:-sin salida} $(grep -m1 -i 'err:' "$tmp/run.log" 2>/dev/null)" ;;
    esac
    if [ -n "${PROBE_LOG:-}" ]; then
        { printf '\n=== prueba del overlay (neo_dxhook)\n%s\n' "${out:-sin salida}"
          grep -a "neo_dxhook\|err:\|NEO_DXHOOK\|Unhandled\|page fault" "$tmp/run.log" | head -n 60 || true
          tail -n 30 "$tmp/run.log"; cat "$tmp/out.txt"; } >> "$PROBE_LOG" 2>/dev/null || true
    fi
    rm -rf "$tmp"
}

d3d12core_selftest() {
    # Prueba real: un .exe que exporta D3D12SDKVersion = 615 pide GetModuleHandleA("D3D12Core.dll").
    local E T b tmp out pid n
    E="$(engine_dir)"; T="$(tools_dir)"
    b="$(ls -d "$NEO_ROOT"/bottles/*/drive_c 2>/dev/null | head -n 1)"; b="${b%/drive_c}"
    [ -n "$b" ] || { warn "No hay botellas: omito la prueba de D3D12Core"; return 0; }
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-d3d12core-test.XXXXXX")"
    cat > "$tmp/test.c" <<'NEOD3D12TEST'
/* Prueba del arreglo NEO_FIX_D3D12CORE: este .exe exporta D3D12SDKVersion = 615 (como el juego) y
 * pide GetModuleHandleA("D3D12Core.dll"), igual que GTA V Enhanced. */
#include <windows.h>
#include <stdio.h>

__declspec(dllexport) DWORD D3D12SDKVersion = 615;

int main(void)
{
    HMODULE m = GetModuleHandleA("D3D12Core.dll");
    const DWORD *v;
    char path[MAX_PATH] = "";

    if (!m) { printf("NEO_D3D12CORE_FAIL GetModuleHandleA devolvió NULL (error %lu)\n", GetLastError()); return 1; }
    v = (const DWORD *)GetProcAddress(m, "D3D12SDKVersion");
    GetModuleFileNameA(m, path, MAX_PATH);
    if (!v) { printf("NEO_D3D12CORE_FAIL %s no exporta D3D12SDKVersion\n", path); return 2; }
    if (*v != 615)
    {
        const DWORD *own = (const DWORD *)GetProcAddress(GetModuleHandleA(NULL), "D3D12SDKVersion");
        printf("NEO_D3D12CORE_FAIL %s dice %lu (esperaba 615) modulo=%p export=%p rva=%#lx exe=%p export_exe=%p valor_exe=%lu\n",
               path, *v, (void *)m, (const void *)v, (unsigned long)((const char *)v - (const char *)m),
               (void *)GetModuleHandleA(NULL), (const void *)own, own ? *own : 0);
        return 3;
    }
    printf("NEO_D3D12CORE_OK %lu %s\n", *v, path);
    return 0;
}
NEOD3D12TEST
    if ! "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/neo-d3d12core-test.exe" "$tmp/test.c" 2> "$tmp/cc.log"; then
        warn "No pude compilar la prueba de D3D12Core ($(head -n 1 "$tmp/cc.log")); el arreglo quedó instalado igual"
        rm -rf "$tmp"; return 0
    fi
    ( wine_env; unset NEO_D3D12CORE; [ -n "${PROBE_LOG:-}" ] && export WINEDEBUG="+loaddll,fixme+module,warn+module"
      WINEPREFIX="$b" "$E/bin/wine" "$tmp/neo-d3d12core-test.exe" > "$tmp/out.txt" 2> "$tmp/run.log" ) &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 90 ]; do sleep 1; n=$((n+1)); done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; echo "NEO_D3D12CORE_FAIL no respondió en 90 s" > "$tmp/out.txt"; fi
    wait "$pid" 2>/dev/null || true
    out="$(tr -d '\r' < "$tmp/out.txt" 2>/dev/null | grep "NEO_D3D12CORE" | head -n 1 || true)"
    case "$out" in
        NEO_D3D12CORE_OK*) ok "Prueba en Wine: GetModuleHandleA(\"D3D12Core.dll\") → D3D12SDKVersion ${out#NEO_D3D12CORE_OK }" ;;
        *) warn "La prueba de D3D12Core no pasó: ${out:-sin salida} $(grep -m1 -i 'err:' "$tmp/run.log" 2>/dev/null)" ;;
    esac
    if [ -n "${PROBE_LOG:-}" ]; then
        { printf '\n=== prueba de D3D12Core\n%s\n' "${out:-sin salida}"; grep -v "font\|:nsi:" "$tmp/run.log" | tail -n 60 || true; } >> "$PROBE_LOG"
    fi
    rm -rf "$tmp"
}

cef_selftest() {
    # Prueba real: un falso SocialClubHelper.exe lanzado como navegador recibe --in-process-gpu
    # y lanzado como subproceso (--type=...) no.
    local E T b tmp out pid n
    E="$(engine_dir)"; T="$(tools_dir)"
    b="$(ls -d "$NEO_ROOT"/bottles/*/drive_c 2>/dev/null | head -n 1)"; b="${b%/drive_c}"
    [ -n "$b" ] || { warn "No hay botellas: omito la prueba del Social Club"; return 0; }
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-cef.XXXXXX")"
    cat > "$tmp/child.c" <<'NEOCHILD'
/* Hace de SocialClubHelper.exe: escribe su línea de comandos en el archivo que recibe. */
#include <windows.h>
#include <stdio.h>
int main(int argc, char **argv)
{
    FILE *f;
    if (argc < 2 || !(f = fopen(argv[1], "w"))) return 2;
    fputs(GetCommandLineA(), f);
    fclose(f);
    return 0;
}
NEOCHILD
    cat > "$tmp/parent.c" <<'NEOPARENT'
/* Lanza el falso SocialClubHelper.exe como proceso navegador y como subproceso (--type=) y
 * revisa que solo el navegador reciba los argumentos del arreglo NEO_FIX_CEF_ARGS. */
#include <windows.h>
#include <stdio.h>
#include <string.h>

static int run(const char *dir, const char *extra, const char *out, char *buf, int n)
{
    char cmd[2048];
    STARTUPINFOA si;
    PROCESS_INFORMATION pi;
    FILE *f;
    size_t r;

    memset(&si, 0, sizeof(si));
    si.cb = sizeof(si);
    snprintf(cmd, sizeof(cmd), "\"%s\\SocialClubHelper.exe\" \"%s\\%s\"%s", dir, dir, out, extra);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) return 0;
    WaitForSingleObject(pi.hProcess, 30000);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    snprintf(cmd, sizeof(cmd), "%s\\%s", dir, out);
    if (!(f = fopen(cmd, "r"))) return 0;
    r = fread(buf, 1, n - 1, f);
    buf[r] = 0;
    fclose(f);
    return 1;
}

int main(void)
{
    char dir[MAX_PATH], *p, a[2048] = "", b[2048] = "";

    GetModuleFileNameA(NULL, dir, MAX_PATH);
    if ((p = strrchr(dir, '\\'))) *p = 0;
    if (!run(dir, "", "nav.txt", a, sizeof(a)) || !run(dir, " --type=renderer", "sub.txt", b, sizeof(b)))
    {
        printf("NEO_CEF_FAIL no pude lanzar el proceso de prueba\n");
        return 2;
    }
    if (strstr(a, "--in-process-gpu") && !strstr(b, "--in-process-gpu"))
    {
        printf("NEO_CEF_OK%s\n", strstr(a, " --in-process-gpu"));
        return 0;
    }
    printf("NEO_CEF_FAIL navegador=[%s] subproceso=[%s]\n", a, b);
    return 1;
}
NEOPARENT
    if ! "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/SocialClubHelper.exe" "$tmp/child.c" 2> "$tmp/cc.log" ||
       ! "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/neo-cef-test.exe" "$tmp/parent.c" 2>> "$tmp/cc.log"; then
        warn "No pude compilar la prueba del Social Club ($(head -n 1 "$tmp/cc.log")); el arreglo quedó instalado igual"
        rm -rf "$tmp"; return 0
    fi
    ( wine_env; unset NEO_SOCIALCLUB_ARGS; WINEPREFIX="$b" "$E/bin/wine" "$tmp/neo-cef-test.exe" > "$tmp/out.txt" 2> "$tmp/run.log" ) &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 90 ]; do sleep 1; n=$((n+1)); done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; echo "NEO_CEF_FAIL no respondió en 90 s" > "$tmp/out.txt"; fi
    wait "$pid" 2>/dev/null || true
    out="$(tr -d '\r' < "$tmp/out.txt" 2>/dev/null | grep "NEO_CEF" | head -n 1 || true)"
    case "$out" in
        NEO_CEF_OK*) ok "Prueba en Wine: el Social Club recibe «${out#NEO_CEF_OK }» (solo el proceso navegador)" ;;
        *) warn "La prueba del Social Club no pasó: ${out:-sin salida} $(grep -m1 -i 'err:' "$tmp/run.log" 2>/dev/null)" ;;
    esac
    rm -rf "$tmp"
}

fix() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --jobs) JOBS="$2"; shift 2 ;;
            *) die "Opción desconocida: $1" ;;
        esac
    done
    [ -n "$JOBS" ] || JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    local E W BD SDK LOG INNER pid dll targets=""
    E="$(engine_dir)"; W="$(src_dir)/sources/wine"; BD="$(build_dir)"
    step "Neo Engine · arreglos del motor ($FIX_IDS)"
    check_platform
    if [ "$DRY" != 1 ]; then
        [ -x "$E/bin/wine" ] || die "No hay motor compilado en $E. Ejecutá primero: bash $0 build"
        [ -f "$W/configure" ] || die "Falta la fuente en $W. Ejecutá: bash $0 build"
        [ -f "$BD/Makefile" ] || die "Falta la carpeta de compilación $BD (sin ella hay que recompilar todo): bash $0 build"
    fi
    [ "$DRY" = 1 ] || gptk_links
    d3d10_split
    metalfx_bridge
    moltenvk
    apply_fixes "$W"
    make_toolbin
    if [ "$SKIP_PREFLIGHT" = 1 ]; then SDK="/SDK"; else
        SDK="$(DEVELOPER_DIR="$(xcode-select -p)" xcrun --sdk macosx --show-sdk-path)" || die "No se pudo resolver el SDK de macOS."
    fi
    for dll in $FIX_DLLS; do targets="$targets dlls/$dll/all"; done
    LOG="$NEO_ROOT/logs/fix-winecx-$CX_VERSION.log"
    INNER="$BD/neo-fix-inner.sh"
    if [ "$DRY" = 1 ]; then
        printf '  [dry-run] arch -x86_64 /bin/bash %s\n' "$INNER"
        inner_env "$BD" "$SDK"; printf 'make -j%s%s\necho NEO_FIX_OK\n' "$JOBS" "$targets"
        return 0
    fi
    mkdir -p "$NEO_ROOT/logs"
    inner_env "$BD" "$SDK" > "$INNER"
    cat >> "$INNER" <<EOF
# Incremental: sin configure y sin make install (make install pisaría los
# módulos de D3DMetal que instaló gptk). Solo se recompilan los DLL arreglados.
make -j$JOBS$targets
echo NEO_FIX_OK
EOF
    chmod +x "$INNER"
    step "Recompilando solo los DLL arreglados:$targets"
    warn "Tarda unos minutos (no es la compilación completa). Log: $LOG"
    ( caffeinate -i arch -x86_64 /bin/bash "$INNER" > "$LOG" 2>&1 ) &
    pid=$!
    wait_build "$pid" "$LOG" || true
    grep -q NEO_FIX_OK "$LOG" || die "La recompilación falló. Últimas líneas:
$(tail -n 15 "$LOG")
Log completo: $LOG"
    install_fixed_dlls
    d3d12core_standin
    dxhook_install
    if ! ucrt_selftest; then
        rollback_fixed_dlls
        die "El motor nuevo no pasó la prueba básica: volví a la versión anterior. Mandame ~/NeoEngine/logs."
    fi
    cef_selftest
    d3d12core_selftest
    dxhook_selftest
    write_manifest
    ok "Motor arreglado. Cerrá y volvé a abrir el Rockstar Games Launcher (o dale ▶ JUGAR)."
}

# ---------- sonda DirectX ----------
# Compila (con el mingw de Homebrew) un .exe mínimo que intenta crear dispositivos DXGI, D3D11,
# D3D10.1+BGRA (el camino de Direct2D) y D3D12 dentro de la botella, en dos variantes de entorno.
probe() {
    local E T b tmp v label extra pid n LOG
    E="$(engine_dir)"; T="$(tools_dir)"
    [ -x "$E/bin/wine" ] || die "No hay motor compilado en $E."
    b="$(ls -d "$NEO_ROOT"/bottles/*/drive_c 2>/dev/null | head -n 1)"; b="${b%/drive_c}"
    [ -n "$b" ] || die "No hay botellas."
    step "Sonda DirectX en la botella $(basename "$b")"
    make_toolbin
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-probe.XXXXXX")"
    cat > "$tmp/probe.c" <<'NEOPROBE'
/* Sonda DirectX del Neo Engine: qué dispositivos se pueden crear en esta botella. */
#define COBJMACROS
#include <initguid.h>
#include <windows.h>
#include <stdio.h>
#include <d3d11.h>
#include <d3d10_1.h>
#include <d3d12.h>
#include <dxgi1_2.h>

typedef HRESULT (WINAPI *pfn_dxgi_factory1)(REFIID, void **);
typedef HRESULT (WINAPI *pfn_d3d10_1)(IDXGIAdapter *, D3D10_DRIVER_TYPE, HMODULE, UINT,
                                      D3D10_FEATURE_LEVEL1, UINT, ID3D10Device1 **);
typedef HRESULT (WINAPI *pfn_d3d12)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);

static void line(const char *what, HRESULT hr, const char *extra)
{
    printf("NEO_PROBE %-28s %s hr=0x%08lx %s\n", what, SUCCEEDED(hr) ? "OK  " : "FAIL",
           (unsigned long)hr, extra ? extra : "");
    fflush(stdout);
}

int main(void)
{
    HMODULE dxgi = LoadLibraryA("dxgi.dll"), d3d11 = LoadLibraryA("d3d11.dll");
    HMODULE d3d10_1 = LoadLibraryA("d3d10_1.dll"), d3d12 = LoadLibraryA("d3d12.dll");
    char buf[256];
    HRESULT hr;

    printf("NEO_PROBE módulos dxgi=%p d3d11=%p d3d10_1=%p d3d12=%p\n",
           (void *)dxgi, (void *)d3d11, (void *)d3d10_1, (void *)d3d12);

    /* 1) DXGI: fábrica y primer adaptador */
    {
        pfn_dxgi_factory1 create = dxgi ? (pfn_dxgi_factory1)GetProcAddress(dxgi, "CreateDXGIFactory1") : NULL;
        IDXGIFactory1 *factory = NULL;
        IDXGIAdapter1 *adapter = NULL;
        DXGI_ADAPTER_DESC1 desc;

        hr = create ? create(&IID_IDXGIFactory1, (void **)&factory) : E_NOINTERFACE;
        if (SUCCEEDED(hr)) hr = IDXGIFactory1_EnumAdapters1(factory, 0, &adapter);
        buf[0] = 0;
        if (SUCCEEDED(hr) && SUCCEEDED(IDXGIAdapter1_GetDesc1(adapter, &desc)))
            snprintf(buf, sizeof(buf), "adaptador=\"%ls\" vendor=%04x device=%04x vram=%luMB", desc.Description,
                     desc.VendorId, desc.DeviceId, (unsigned long)(desc.DedicatedVideoMemory >> 20));
        line("dxgi fábrica+adaptador", hr, buf);
        if (adapter) IDXGIAdapter1_Release(adapter);
        if (factory) IDXGIFactory1_Release(factory);
    }

    /* 2) D3D11 (con y sin BGRA, que es lo que pide Direct2D) */
    {
        PFN_D3D11_CREATE_DEVICE create = d3d11 ? (PFN_D3D11_CREATE_DEVICE)GetProcAddress(d3d11, "D3D11CreateDevice") : NULL;
        UINT flags[2] = { 0, D3D11_CREATE_DEVICE_BGRA_SUPPORT };
        const char *names[2] = { "d3d11 hardware", "d3d11 hardware+BGRA" };
        int i;

        for (i = 0; i < 2; i++)
        {
            ID3D11Device *dev = NULL;
            D3D_FEATURE_LEVEL fl = 0;
            hr = create ? create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, flags[i], NULL, 0, D3D11_SDK_VERSION,
                                 &dev, &fl, NULL) : E_NOINTERFACE;
            snprintf(buf, sizeof(buf), "nivel=0x%x", (unsigned)fl);
            line(names[i], hr, buf);
            if (dev) ID3D11Device_Release(dev);
        }
    }

    /* 3) D3D10.1 + BGRA: el camino de Direct2D (la interfaz del Rockstar Games Launcher) */
    {
        pfn_d3d10_1 create = d3d10_1 ? (pfn_d3d10_1)GetProcAddress(d3d10_1, "D3D10CreateDevice1") : NULL;
        D3D10_FEATURE_LEVEL1 levels[3] = { D3D10_FEATURE_LEVEL_10_1, D3D10_FEATURE_LEVEL_10_0, D3D10_FEATURE_LEVEL_9_3 };
        const char *names[3] = { "d3d10.1 BGRA nivel 10_1", "d3d10.1 BGRA nivel 10_0", "d3d10.1 BGRA nivel 9_3" };
        int i;

        for (i = 0; i < 3; i++)
        {
            ID3D10Device1 *dev = NULL;
            hr = create ? create(NULL, D3D10_DRIVER_TYPE_HARDWARE, NULL, D3D10_CREATE_DEVICE_BGRA_SUPPORT,
                                 levels[i], D3D10_1_SDK_VERSION, &dev) : E_NOINTERFACE;
            line(names[i], hr, NULL);
            if (dev) ID3D10Device1_Release(dev);
        }
    }

    /* 4) D3D12 (lo que usa GTA V Enhanced) */
    {
        pfn_d3d12 create = d3d12 ? (pfn_d3d12)GetProcAddress(d3d12, "D3D12CreateDevice") : NULL;
        ID3D12Device *dev = NULL;
        hr = create ? create(NULL, D3D_FEATURE_LEVEL_12_0, &IID_ID3D12Device, (void **)&dev) : E_NOINTERFACE;
        line("d3d12 nivel 12_0", hr, NULL);
        if (dev) ID3D12Device_Release(dev);
    }
    printf("NEO_PROBE fin\n");
    return 0;
}
NEOPROBE
    "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/neo-dx-probe.exe" "$tmp/probe.c" 2> "$tmp/cc.log" || {
        sed -n '1,8p' "$tmp/cc.log"; rm -rf "$tmp"; die "No pude compilar la sonda."; }
    mkdir -p "$NEO_ROOT/logs"; LOG="$NEO_ROOT/logs/probe.log"
    printf '[neo] %s · sonda DirectX · botella %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$b" > "$LOG"
    for v in 1 2; do
        case "$v" in
            1) label="igual que el launcher (dxgi,d3d11,d3d12=b)"; extra="" ;;
            2) label="+ WINE_D3D_CONFIG=renderer=gl (WineD3D por OpenGL; MoltenVK no tiene transform feedback)"; extra="renderer=gl" ;;
        esac
        printf '\n=== variante %s: %s\n' "$v" "$label" | tee -a "$LOG"
        ( wine_env
          export WINEPREFIX="$b" ROSETTA_ADVERTISE_AVX=1 WINEMSYNC=1 WINEDLLOVERRIDES="dxgi,d3d11,d3d12=b"
          export WINEDEBUG="err+all,warn+d3d10core,warn+d3d11,warn+dxgi,warn+d3d12,warn+d2d,warn+d3d,warn+module"
          [ -n "$extra" ] && export WINE_D3D_CONFIG="$extra"
          exec "$E/bin/wine" "$tmp/neo-dx-probe.exe" ) > "$tmp/out$v.txt" 2> "$tmp/err$v.txt" &
        pid=$!; n=0
        while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 90 ]; do sleep 1; n=$((n+1)); done
        if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; echo "NEO_PROBE (no respondió en 90 s)" >> "$tmp/out$v.txt"; fi
        wait "$pid" 2>/dev/null || true
        grep "NEO_PROBE" "$tmp/out$v.txt" | tr -d '\r' | tee -a "$LOG" || echo "  (sin salida de la sonda)" | tee -a "$LOG"
        printf -- '--- wine (variante %s)\n' "$v" >> "$LOG"
        grep -vE "font|:nsi:|lock_display_devices" "$tmp/err$v.txt" | tail -n 80 >> "$LOG" || true
    done
    wine_windows "$b" "$LOG" front
    PROBE_LOG="$LOG" d3d12core_selftest
    PROBE_LOG="$LOG" NEO_DXHOOK_DEBUG="err+all,warn+seh,trace+module" dxhook_selftest
    rm -rf "$tmp"
    ok "Sonda lista: $LOG"
}

# ---------- ventanas ----------
# Lista las ventanas de la botella (lo que cree Wine y lo que muestra macOS) y, con "front",
# trae al frente las de los programas abiertos (Rockstar Games Launcher / Social Club).
mac_windows() {
    osascript -l JavaScript "$1" ${3:+"$3"} 2>&1 | tr -d '\r' | sed -n '1,40p' | tee -a "$2" || true
}

wine_windows() {
    local E T b LOG mode tmp pid n
    b="$1"; LOG="$2"; mode="${3:-}"

    E="$(engine_dir)"; T="$(tools_dir)"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/neo-win.XXXXXX")"
    cat > "$tmp/winlist.c" <<'NEOWIN'
/* Lista las ventanas de la botella y, con "front", trae al frente las de los programas
 * (Rockstar Games Launcher, Social Club...) para que macOS las muestre. */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

static int front;
static DWORD self;

static void put_utf8(const WCHAR *s)
{
    char buf[800];
    int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, buf, sizeof(buf), NULL, NULL);
    if (n > 1) fwrite(buf, 1, n - 1, stdout);
}

static BOOL CALLBACK each_child(HWND hwnd, LPARAM depth)
{
    WCHAR cls[100] = L"", title[100] = L"";
    RECT r = {0};
    GetClassNameW(hwnd, cls, 100);
    GetWindowTextW(hwnd, title, 100);
    GetWindowRect(hwnd, &r);
    printf("NEO_WIN     hija vis=%d rect=%ld,%ld,%ld,%ld style=%08lx ex=%08lx clase=\"", IsWindowVisible(hwnd) ? 1 : 0,
           r.left, r.top, r.right, r.bottom, (unsigned long)GetWindowLongW(hwnd, GWL_STYLE),
           (unsigned long)GetWindowLongW(hwnd, GWL_EXSTYLE));
    put_utf8(cls);
    printf("\" titulo=\"");
    put_utf8(title);
    printf("\"\n");
    (void)depth;
    return TRUE;
}

static int system_exe(const WCHAR *b)
{
    static const WCHAR *names[] = {L"explorer.exe", L"services.exe", L"winedevice.exe", L"plugplay.exe",
                                   L"svchost.exe", L"rpcss.exe", L"conhost.exe", L"neo-winlist.exe"};
    unsigned i;
    for (i = 0; i < sizeof(names) / sizeof(names[0]); i++)
        if (!_wcsicmp(b, names[i])) return 1;
    return 0;
}

static BOOL CALLBACK each(HWND hwnd, LPARAM lparam)
{
    DWORD pid = 0, n = MAX_PATH;
    WCHAR title[200] = L"", cls[100] = L"", exe[MAX_PATH] = L"?";
    WCHAR *base;
    RECT r = {0};
    HANDLE proc;
    LONG style, exstyle;
    int vis;

    (void)lparam;
    GetWindowThreadProcessId(hwnd, &pid);
    if (pid == self) return TRUE;
    GetWindowTextW(hwnd, title, 200);
    GetClassNameW(hwnd, cls, 100);
    if ((proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid)))
    {
        QueryFullProcessImageNameW(proc, 0, exe, &n);
        CloseHandle(proc);
    }
    base = wcsrchr(exe, L'\\');
    base = base ? base + 1 : exe;
    if (system_exe(base)) return TRUE;
    GetWindowRect(hwnd, &r);
    style = GetWindowLongW(hwnd, GWL_STYLE);
    exstyle = GetWindowLongW(hwnd, GWL_EXSTYLE);
    vis = IsWindowVisible(hwnd) ? 1 : 0;
    printf("NEO_WIN ");
    put_utf8(base);
    printf(" pid=%lu vis=%d min=%d rect=%ld,%ld,%ld,%ld style=%08lx ex=%08lx clase=\"", (unsigned long)pid, vis,
           IsIconic(hwnd) ? 1 : 0, r.left, r.top, r.right, r.bottom, (unsigned long)style, (unsigned long)exstyle);
    put_utf8(cls);
    printf("\" titulo=\"");
    put_utf8(title);
    printf("\"\n");
    if (vis && r.right - r.left > 100 && r.bottom - r.top > 100)
    {
        EnumChildWindows(hwnd, each_child, 0);
    }
    if (front && vis && (style & WS_CAPTION) == WS_CAPTION && r.right - r.left > 100 && r.bottom - r.top > 100)
    {
        BOOL a, b, c;
        if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
        a = SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
        b = SetForegroundWindow(hwnd);
        Sleep(1500);
        c = SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        printf("NEO_WIN   -> al frente: encima=%d primer_plano=%d normal=%d\n", a ? 1 : 0, b ? 1 : 0, c ? 1 : 0);
    }
    fflush(stdout);
    return TRUE;
}

int main(int argc, char **argv)
{
    front = argc > 1 && !strcmp(argv[1], "front");
    self = GetCurrentProcessId();
    printf("NEO_WIN pantalla=%dx%d escritorio_virtual=%d,%d %dx%d\n", GetSystemMetrics(SM_CXSCREEN),
           GetSystemMetrics(SM_CYSCREEN), GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN),
           GetSystemMetrics(SM_CXVIRTUALSCREEN), GetSystemMetrics(SM_CYVIRTUALSCREEN));
    EnumWindows(each, 0);
    printf("NEO_WIN fin\n");
    fflush(stdout);
    return 0;
}
NEOWIN
    cat > "$tmp/macwin.js" <<'NEOMAC'
// Ventanas que macOS tiene de los procesos de Wine (dueño, capa, alfa, si están en pantalla).
// Con "front", activa (trae adelante) los procesos de Wine que tienen una ventana grande en pantalla.
ObjC.import('CoreGraphics');
ObjC.import('AppKit');
function run(argv) {
    var front = argv && argv[0] === 'front';
    var raw = $.CGWindowListCopyWindowInfo(0, 0);
    var all = ObjC.deepUnwrap(ObjC.castRefToObject(raw)) || [];
    var out = [], pids = {};
    all.forEach(function (w) {
        var owner = String(w.kCGWindowOwnerName || '');
        if (!/wine|\.exe|rockstar|social|preloader/i.test(owner)) return;
        var b = w.kCGWindowBounds || {};
        out.push('NEO_MAC dueño=' + owner + ' pid=' + w.kCGWindowOwnerPID + ' ventana=' + w.kCGWindowNumber +
                 ' capa=' + w.kCGWindowLayer + ' alfa=' + w.kCGWindowAlpha +
                 ' en_pantalla=' + (w.kCGWindowIsOnscreen ? 1 : 0) +
                 ' rect=' + b.X + ',' + b.Y + ' ' + b.Width + 'x' + b.Height);
        if (w.kCGWindowIsOnscreen && b.Width > 100 && b.Height > 100) pids[w.kCGWindowOwnerPID] = 1;
    });
    if (front) {
        Object.keys(pids).forEach(function (pid) {
            var app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(parseInt(pid, 10));
            var ok = false;
            if (app && !app.isNil()) ok = app.activateWithOptions(3);  // todas las ventanas, ignorando otras apps
            out.push('NEO_MAC activar pid=' + pid + ' -> ' + (ok ? 'ok' : 'no'));
        });
    }
    return out.length ? out.join('\n') : 'NEO_MAC macOS no tiene ninguna ventana de procesos de Wine';
}
NEOMAC
    printf '\n=== ventanas según macOS\n' | tee -a "$LOG"
    mac_windows "$tmp/macwin.js" "$LOG"
    printf -- '--- app al frente: %s\n' "$(lsappinfo info -only name "$(lsappinfo front 2>/dev/null)" 2>/dev/null | tr -d '\n')" | tee -a "$LOG"
    lsappinfo list 2>/dev/null | awk '/^ *[0-9]+\) "/{p=($0 ~ /[Ww]ine|\.exe|preloader|Rockstar|Social/)} p' | sed -n '1,40p' >> "$LOG" || true
    if "$T/x86_64-w64-mingw32-gcc" -O1 -o "$tmp/neo-winlist.exe" "$tmp/winlist.c" -luser32 2> "$tmp/cc.log"; then
        printf '\n=== ventanas de la botella%s\n' "${mode:+ (trayéndolas al frente)}" | tee -a "$LOG"
        ( wine_env; export WINEPREFIX="$b" ROSETTA_ADVERTISE_AVX=1 WINEMSYNC=1 WINEDEBUG=-all
          exec "$E/bin/wine" "$tmp/neo-winlist.exe" "${mode:-list}" ) > "$tmp/win.txt" 2>/dev/null &
        pid=$!; n=0
        while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 60 ]; do sleep 1; n=$((n+1)); done
        kill -0 "$pid" 2>/dev/null && kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        grep "NEO_WIN" "$tmp/win.txt" | tr -d '\r' | tee -a "$LOG" || echo "  (sin salida)" | tee -a "$LOG"
    else
        sed -n '1,5p' "$tmp/cc.log" | tee -a "$LOG"
    fi
    if [ -n "$mode" ]; then
        sleep 2
        printf '\n=== ventanas según macOS (activando las de Wine)\n' | tee -a "$LOG"
        mac_windows "$tmp/macwin.js" "$LOG" front
        sleep 1
        printf -- '--- app al frente: %s\n' "$(lsappinfo info -only name "$(lsappinfo front 2>/dev/null)" 2>/dev/null | tr -d '\n')" | tee -a "$LOG"
    fi
    rm -rf "$tmp"
}

windows_cmd() {
    local E b LOG mode="front"
    [ "${1:-}" = "--list" ] && mode=""
    E="$(engine_dir)"
    [ -x "$E/bin/wine" ] || die "No hay motor compilado en $E."
    b="$(ls -d "$NEO_ROOT"/bottles/*/drive_c 2>/dev/null | head -n 1)"; b="${b%/drive_c}"
    [ -n "$b" ] || die "No hay botellas."
    step "Ventanas de la botella $(basename "$b")"
    make_toolbin
    mkdir -p "$NEO_ROOT/logs"; LOG="$NEO_ROOT/logs/windows.log"
    printf '[neo] %s · ventanas · botella %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$b" > "$LOG"
    wine_windows "$b" "$LOG" "$mode"
    ok "Listo: $LOG"
}

# ---------- botellas ----------
bottle() {
    local name="${1:-GTA}" E BT
    case "$name" in *[!A-Za-z0-9._-]*|"") die "Nombre de botella inválido (usa letras, números, . _ -): $name" ;; esac
    E="$(engine_dir)"; BT="$NEO_ROOT/bottles/$name"
    [ -x "$E/bin/wine" ] || die "No hay motor compilado en $E."
    [ -e "$BT" ] && die "Ya existe la botella $BT"
    step "Creando botella «${name}» (Windows 10, 64 bits)"
    mkdir -p "$BT"
    wine_env
    export WINEPREFIX="$BT"
    "$E/bin/wine" wineboot --init > "$BT/wineboot.log" 2>&1 || { tail -n 20 "$BT/wineboot.log"; die "wineboot falló"; }
    "$E/bin/wineserver" -w
    "$E/bin/wine" winecfg -v win10 >> "$BT/wineboot.log" 2>&1 || warn "No se pudo fijar Windows 10 (podés hacerlo con winecfg)"
    "$E/bin/wineserver" -w
    [ -d "$BT/drive_c" ] || die "La botella no tiene drive_c (ver $BT/wineboot.log)"
    # wineboot puede cortarse sin devolver error (p. ej. «could not load kernel32.dll, status c0000135»):
    # sin kernel32 la botella no sirve y el instalador de Steam termina con «código 53».
    [ -f "$BT/drive_c/windows/system32/kernel32.dll" ] || { tail -n 20 "$BT/wineboot.log"; die "wineboot no terminó: la botella no tiene kernel32.dll (ver $BT/wineboot.log)"; }
    neo_files_to_bottle "$BT" || true
    ok "Botella lista: $BT"
}

status() {
    local e b v
    step "Neo Engine en $NEO_ROOT"
    for e in "$NEO_ROOT"/engine/*; do
        [ -x "$e/bin/wine" ] || continue
        v="sin D3DMetal"; [ -f "$e/D3DMETAL_VERSION" ] && v="D3DMetal $(cat "$e/D3DMETAL_VERSION")"
        ok "Motor $(basename "$e") · $v"
    done
    for b in "$NEO_ROOT"/bottles/*; do
        [ -d "$b/drive_c" ] && ok "Botella $(basename "$b")"
    done
    return 0
}

# ---------- motor para repartir ----------
# El motor de esta Mac pide el macOS con el que se compiló. El paquete necesita uno que abra desde
# macOS $WINE_DEPLOY_TARGET: se compila aparte (dist/ y build/dist-…), con la misma fuente y los mismos
# arreglos, sin tocar el motor ni las botellas de esta Mac. El paquete toma de acá los programas de Mac.
dist() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --jobs) JOBS="$2"; shift 2 ;;
            *) die "Opción desconocida: $1" ;;
        esac
    done
    [ -n "$JOBS" ] || JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    NEO_ENGINE_DIR="$NEO_ROOT/dist/winecx-$CX_VERSION"
    NEO_BUILD_DIR="$NEO_ROOT/build/dist-winecx-$CX_VERSION"
    local E W BD SDK SEED LOG INNER pid
    E="$(engine_dir)"; W="$(src_dir)/sources/wine"; BD="$(build_dir)"
    step "Neo Engine · motor para repartir (abre desde macOS $WINE_DEPLOY_TARGET)"
    check_platform
    if [ "$DRY" != 1 ]; then
        [ -f "$W/configure" ] || die "Falta la fuente en $W. Ejecutá primero: bash $0 build"
        [ -d "$(deps_dir)/lib" ] || die "Faltan las bibliotecas en $(deps_dir). Ejecutá primero: bash $0 build"
    fi
    make_toolbin
    if [ "$SKIP_PREFLIGHT" = 1 ]; then SDK="/SDK"; else
        SDK="$(DEVELOPER_DIR="$(xcode-select -p)" xcrun --sdk macosx --show-sdk-path)" || die "No se pudo resolver el SDK de macOS."
    fi
    ok "SDK: $SDK · macOS mínimo: $WINE_DEPLOY_TARGET"
    [ "$DRY" = 1 ] || build_deps "$SDK"       # SDL2 y cualquier biblioteca nueva (las que ya están se saltean)
    apply_fixes "$W"
    SEED="$(soname_seed)"
    LOG="$NEO_ROOT/logs/build-dist-winecx-$CX_VERSION.log"
    INNER="$BD/neo-build-inner.sh"
    if [ "$DRY" = 1 ]; then
        printf '  [dry-run] motor en %s, compilado en %s\n' "$E" "$BD"
        inner_env "$BD" "$SDK"; return 0
    fi
    mkdir -p "$NEO_ROOT/logs" "$BD" "$E"
    write_inner_script "$INNER" "$W" "$BD" "$E" "$SDK" "$SEED"
    step "Compilando con $JOBS procesos (log: $LOG)"
    warn "La primera vez tarda entre 45 y 120 minutos; después, solo lo que cambió. Dejá la Mac enchufada."
    ( caffeinate -i arch -x86_64 /bin/bash "$INNER" > "$LOG" 2>&1 ) &
    pid=$!
    wait_build "$pid" "$LOG" || true
    grep -q NEO_BUILD_OK "$LOG" || die "La compilación falló. Últimas líneas:
$(tail -n 15 "$LOG")
Log completo: $LOG"
    verify_engine
    write_manifest
    ok "Motor para repartir listo: $E"
}

usage() { sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; }

cmd="${1:-help}"; [ $# -gt 0 ] && shift
case "$cmd" in
    doctor)       doctor ;;
    build)        build "$@" ;;
    dist)         dist "$@" ;;
    gptk)         gptk "${1:-}" ;;
    gptk-remove)  gptk_remove ;;
    bottle)       bottle "${1:-GTA}" ;;
    fix)          fix "$@" ;;
    probe)        check_platform; probe ;;
    windows)      check_platform; windows_cmd "${1:-}" ;;
    links)        gptk_links ;;
    d3d10split)   d3d10_split ;;
    moltenvk)     check_platform; moltenvk ;;
    status)       status ;;
    help|-h|--help) usage ;;
    *) usage; die "Comando desconocido: $cmd" ;;
esac
