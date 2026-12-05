/*
 * EpicGamesLauncher.exe (stub) - GTAV Neo Launcher
 *
 * NO es el Epic Games Launcher real. Recibe como argumentos el ejecutable a
 * lanzar (PlayGTAV.exe) y sus parametros, lo crea como proceso HIJO y espera
 * a que termine. Asi el Rockstar Games Launcher ve que el juego fue iniciado
 * por un proceso llamado EpicGamesLauncher.exe (fix del error "Buy Now").
 *
 * Basado en la idea de heroic-epic-integration (MIT, Etaash Mathamsetty).
 *
 * Uso:   EpicGamesLauncher.exe "C:\ruta\PlayGTAV.exe" -arg1 -arg2 ...
 * mingw: x86_64-w64-mingw32-gcc -O2 -s -mwindows -nostdlib -e entry \
 *        -o EpicGamesLauncher.exe stub.c -lkernel32
 */
#ifdef __MINGW32__
#include <windows.h>
#else
/* Declaraciones minimas para compilar sin el SDK de Windows (clang + lld-link) */
typedef unsigned short WCHAR;
typedef WCHAR *LPWSTR;
typedef const WCHAR *LPCWSTR;
typedef void *HANDLE;
typedef unsigned long DWORD;
typedef int BOOL;
typedef unsigned short WORD;
typedef unsigned char BYTE;
#define WINAPI __stdcall
#define INFINITE 0xFFFFFFFFUL
typedef struct {
    DWORD cb; LPWSTR lpReserved; LPWSTR lpDesktop; LPWSTR lpTitle;
    DWORD dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars;
    DWORD dwFillAttribute, dwFlags; WORD wShowWindow; WORD cbReserved2;
    BYTE *lpReserved2; HANDLE hStdInput, hStdOutput, hStdError;
} STARTUPINFOW;
typedef struct {
    HANDLE hProcess; HANDLE hThread; DWORD dwProcessId; DWORD dwThreadId;
} PROCESS_INFORMATION;
__declspec(dllimport) LPWSTR WINAPI GetCommandLineW(void);
__declspec(dllimport) BOOL WINAPI CreateProcessW(LPCWSTR, LPWSTR, void *, void *,
        BOOL, DWORD, void *, LPCWSTR, STARTUPINFOW *, PROCESS_INFORMATION *);
__declspec(dllimport) DWORD WINAPI WaitForSingleObject(HANDLE, DWORD);
__declspec(dllimport) BOOL WINAPI GetExitCodeProcess(HANDLE, DWORD *);
__declspec(dllimport) BOOL WINAPI CloseHandle(HANDLE);
__declspec(dllimport) void WINAPI ExitProcess(unsigned int);
#endif

#define BUF_CHARS 32768
static WCHAR g_cmd[BUF_CHARS];
static STARTUPINFOW g_si;
static PROCESS_INFORMATION g_pi;

void entry(void)
{
    LPWSTR p = GetCommandLineW();
    unsigned int i = 0;
    DWORD code = 0;

    /* 1) Saltar argv[0] (nuestro propio nombre, con o sin comillas) */
    if (*p == L'"') {
        p++;
        while (*p && *p != L'"') p++;
        if (*p) p++;
    } else {
        while (*p && *p != L' ' && *p != L'\t') p++;
    }
    while (*p == L' ' || *p == L'\t') p++;

    /* Sin argumentos: no hay nada que lanzar */
    if (!*p) ExitProcess(0);

    /* 2) Copiar el resto de la linea (CreateProcessW necesita buffer escribible) */
    while (p[i] && i < BUF_CHARS - 1) { g_cmd[i] = p[i]; i++; }
    g_cmd[i] = 0;

    /* 3) Lanzar como hijo heredando entorno y directorio de trabajo */
    g_si.cb = sizeof(g_si);
    if (!CreateProcessW(0, g_cmd, 0, 0, 0, 0, 0, 0, &g_si, &g_pi))
        ExitProcess(2);

    /* 4) Esperar al juego y devolver su codigo de salida */
    WaitForSingleObject(g_pi.hProcess, INFINITE);
    GetExitCodeProcess(g_pi.hProcess, &code);
    CloseHandle(g_pi.hThread);
    CloseHandle(g_pi.hProcess);
    ExitProcess((unsigned int)code);
}
