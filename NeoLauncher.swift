// NeoLauncher.swift — Neo Launcher para NeoEngine (SwiftUI nativo, macOS 13+)
//
// Interfaz liviana para tu motor: la lógica vive en ~/NeoEngine/cs2_launcher.py
// (lanzar con D3DMetal/MSync, optimizaciones, instalar con Steam, diagnóstico).
// Esta app solo la muestra y le da órdenes; al darle a Jugar se puede cerrar sola
// para no ocupar memoria durante la partida.
//
// Compilar: bash ~/NeoEngine/launcher-app/build.sh

import AppKit
import Combine
import SwiftUI
import WebKit

// MARK: - Rutas y estilo

let kHome = FileManager.default.homeDirectoryForCurrentUser
let kLauncherPath = kHome.appendingPathComponent("NeoEngine/cs2_launcher.py").path
let kLogsDir = kHome.appendingPathComponent("NeoEngine/logs")
/// El Python de Neo Launcher: el portátil si se instaló (Macs sin herramientas de desarrollo), si no el del sistema.
var kPython: String {
    FileManager.default.isExecutableFile(atPath: kPortablePython) ? kPortablePython : "/usr/bin/python3"
}
let kAccent = Color(red: 0.24, green: 0.62, blue: 1.0)    // azul Neo (el mismo del logo)
let kDonatePink = Color(red: 1.0, green: 0.42, blue: 0.55) // rosa del botón de donar (el mismo de la web)
/// Donaciones (Cafecito, cobra en Mercado Pago) y página web del proyecto.
let kDonateURL = URL(string: "https://cafecito.app/neo-engine")!
let kWebsiteURL = URL(string: "https://44pj95ptcs-stack.github.io/neo-launcher/")!

enum Theme {
    static let background = LinearGradient(
        colors: [Color(red: 0.075, green: 0.082, blue: 0.11), Color(red: 0.04, green: 0.045, blue: 0.065)],
        startPoint: .top, endPoint: .bottom)
    static let card = Color.white.opacity(0.055)
    static let stroke = Color.white.opacity(0.09)
}

func steamArt(_ appid: String, _ file: String) -> [URL] {
    [
        "https://shared.cloudflare.steamstatic.com/store_item_assets/steam/apps/\(appid)/\(file)",
        "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appid)/\(file)",
    ].compactMap { URL(string: $0) }
}

// MARK: - Modelos (JSON del motor)

struct Game: Codable, Identifiable, Hashable {
    let appid: String
    let name: String
    let installdir: String
    let state: String
    let size_gb: Double
    let progress: Double?
    let blocked: String?          // motivo si no puede andar con el motor (anti-cheat, falla conocida)
    let retry: Bool?              // se puede volver a probar (falla tuya o conocida, no anti-cheat)
    let compat: CompatBadge?      // cómo anduvo con tu motor

    var id: String { appid }
    var ref: GameRef { GameRef(key: "steam:" + appid, title: displayName) }
    var playable: Bool { (blocked ?? "").isEmpty }
    var isCS2: Bool { appid == "730" }
    var displayName: String { isCS2 ? "Counter-Strike 2" : name }
    var isInstalled: Bool { state == "installed" }
    var stateLabel: String {
        switch state {
        case "installed": return "Instalado"
        case "downloading": return "Descargando"
        case "paused": return "En pausa"
        case "update": return "Necesita actualización"
        default: return "Pendiente"
        }
    }
}

struct LibraryInfo: Codable {
    let steam_running: Bool
    let games: [Game]
    let errors: [String]
    var owned: [OwnedSteamGame]? = nil
    var steam_logged: Bool? = nil    // sin sesión de Steam no hay juegos de Steam para descargar
}

struct StatusInfo: Codable {
    let engine: String
    let d3dmetal: String
    let bottle: String
    let steam_running: Bool
    let game_running: String?
    let pressure: Int?
    let swap_mb: Double?
    let low_power: Bool
    let on_battery: Bool
    let errors: [String]
    let pending_report: PendingReport?
}

struct SettingItem: Codable, Identifiable {
    let key: String
    let label: String
    let kind: String
    let choices: [String]?
    let value: String
    var id: String { key }
}

struct SessionItem: Codable, Hashable {
    let level: String
    let message: String
}

struct SessionInfo: Codable {
    let when: String
    let appid: String?
    let game: String?
    let items: [SessionItem]
}

// Juegos de tu cuenta de Steam que todavía no descargaste.
struct OwnedSteamGame: Codable, Identifiable, Hashable {
    let appid: String
    let name: String
    let image: String
    let mac_native: Bool

    var id: String { "steam:" + appid }
    var art: [URL] {
        var urls: [URL] = []
        if !image.isEmpty { urls.append(URL(fileURLWithPath: image)) }
        return urls + steamArt(appid, "header.jpg")
    }
}

struct EpicJob: Codable, Hashable {
    let key: String
    let kind: String?
    let title: String?
    let state: String
    let progress: Double?
    let eta: String?
    let speed: String?
    let message: String?

    var running: Bool { state == "running" }
    var paused: Bool { state == "paused" }
    var failed: Bool { state == "error" || state == "stopped" }
    var text: String? {
        guard let m = message, !m.isEmpty else { return nil }
        return m
    }
}

/// Las portadas de Epic pesan varios MB: pedimos una versión chica al CDN.
func epicImageURL(_ s: String) -> URL? {
    guard !s.isEmpty else { return nil }
    return URL(string: s.contains("?") ? s : s + "?resize=1&w=640")
}

struct EpicGame: Codable, Identifiable, Hashable {
    let app_name: String
    let title: String
    let image: String
    let tall: String
    let installed: Bool
    let install_path: String
    let size_gb: Double
    let cloud_only: Bool
    let is_gta: Bool
    let job: EpicJob?
    let source: String?          // "egl" = lo instaló el programa de Epic; "legendary" = el launcher
    let downloading: Bool?       // descargándose en el programa de Epic
    let blocked: String?         // motivo si no puede andar con el motor
    let retry: Bool?
    let compat: CompatBadge?
    let cloud_saves: Bool?       // sincroniza partidas con la nube de Epic

    var id: String { app_name }
    var ref: GameRef { GameRef(key: "epic:" + app_name, title: title) }
    var fromEGL: Bool { source == "egl" }
    var playable: Bool { (blocked ?? "").isEmpty }
    var isDownloading: Bool { downloading == true }
    var art: [URL] { [image, tall].compactMap { epicImageURL($0) } }
}

struct GTAInfo: Codable, Hashable {
    let app_name: String
    let title: String
    let owned: Bool
    let installed: Bool
    let install_path: String
    let size_gb: Double
    let steps: [String: Bool]
    let ready: Bool
    let image: String
}

struct EGLInfo: Codable {
    let installed: Bool
    let running: Bool
    let engine_ready: Bool
}

struct EpicInfo: Codable {
    let egl: EGLInfo?
    let legendary: Bool
    let user: String
    let login_url: String
    let bottle: Bool
    let free_gb: Double
    let updated: Double
    let error: String
    let games: [EpicGame]
    let gta: GTAInfo
    let jobs: [EpicJob]

    func job(_ key: String) -> EpicJob? { jobs.first { $0.key == key } }
}

struct EpicLoginResult: Codable {
    let ok: Bool
    let user: String?
    let error: String?
}

/// Un juego para descargar en la Biblioteca (de Steam o de Epic).
struct OwnedItem: Identifiable, Hashable {
    let id: String
    let source: String      // "Steam" | "Epic"
    let key: String         // appid de Steam o app_name de Epic
    let name: String
    let art: [URL]
    let macNative: Bool
    let antiCheat: Bool
    let job: EpicJob?
}

// Tienda: juegos de Steam (se leen con JSONSerialization para tolerar cambios en la API).
struct StoreGame: Identifiable, Hashable {
    let id: Int
    let name: String
    var finalCents: Int? = nil       // nil = precio desconocido
    var originalCents: Int? = nil
    var discount: Int = 0
    var currency: String? = nil
    var windows: Bool? = nil
    var mac: Bool? = nil
    var image: URL? = nil

    var isFree: Bool { finalCents == 0 }
    var antiCheat: Bool { kKernelAntiCheat.contains(id) }

    var priceText: String? {
        guard let c = finalCents else { return nil }
        return c == 0 ? "Gratis" : formatMoney(c, currency)
    }

    var originalText: String? {
        guard discount > 0, let o = originalCents, let f = finalCents, o > f else { return nil }
        return formatMoney(o, currency)
    }

    var art: [URL] {
        var urls: [URL] = []
        if let image = image { urls.append(image) }
        return urls + steamArt(String(id), "header.jpg")
    }
}

struct StoreSection: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    var games: [StoreGame]
}

/// Juegos con anti-cheat a nivel kernel que no funcionan con Wine en Mac.
let kKernelAntiCheat: Set<Int> = [359550, 578080, 1172470, 1085660, 1938090, 252490, 2807960, 2507950]

/// Hardware de Valve que aparece entre los más vendidos (no es un juego).
let kHardware = ["Steam Machine", "Steam Deck", "Steam Controller", "Steam Frame", "Valve Index"]

/// Juegos livianos de Windows, sin anti-cheat, que van bien con 8 GB de memoria.
let kLightGames: [(Int, String)] = [
    (1145350, "Hades II"),
    (1030300, "Hollow Knight: Silksong"),
    (2379780, "Balatro"),
    (504230, "Celeste"),
    (588650, "Dead Cells"),
    (1794680, "Vampire Survivors"),
    (105600, "Terraria"),
    (646570, "Slay the Spire"),
    (268910, "Cuphead"),
    (620, "Portal 2"),
    (220, "Half-Life 2"),
    (440, "Team Fortress 2"),
]

func formatMoney(_ cents: Int, _ currency: String?) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.locale = Locale(identifier: "es_AR")
    let code = currency ?? "USD"
    f.currencyCode = code
    if code == "USD" { f.currencySymbol = "US$" }
    return f.string(from: NSNumber(value: Double(cents) / 100.0)) ?? String(format: "%@ %.2f", code, Double(cents) / 100.0)
}

func jsonInt(_ v: Any?) -> Int? {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) }
    return nil
}

func jsonBool(_ v: Any?) -> Bool? {
    if let b = v as? Bool { return b }
    if let n = v as? NSNumber { return n.boolValue }
    return nil
}

// MARK: - Motor (proceso Python)

@MainActor
final class Backend: ObservableObject {
    @Published var library = LibraryInfo(steam_running: false, games: [], errors: [])
    @Published var status: StatusInfo?
    @Published var settings: [SettingItem] = []
    @Published var lastSession: SessionInfo?
    @Published var epic: EpicInfo?
    @Published var compat: CompatInfo?
    @Published var toast: String?
    @Published var loaded = false
    @Published var settingsFor: GameRef?          // hoja de ajustes de un juego
    @Published var reportFor: PendingReport?      // «¿cómo anduvo?» al volver de jugar
    @Published var acSheet = false                // Assetto Corsa: elegir auto, pista y modo
    @Published var setup: SetupInfo?              // qué falta instalar (asistente de primer inicio)
    @Published var pythonReady = pythonAvailable()
    @Published var pythonBusy = false
    @Published var pythonStatus: String?
    var needsSetup: Bool { !pythonReady || setup?.ready == false }
    private var answeredReports: Set<String> = []
    private var resumedJobs: Set<String> = []
    /// Cambiarlo reconstruye toda la vista (recupera la ventana si SwiftUI dejó de dibujarla).
    @Published var renderToken = UUID()
    private var ticks = 0
    private var memSource: DispatchSourceMemoryPressure?
    private var memoryWasCritical = false
    private var lastGameRunning: String?
    private var statusSeen = false
    private var epicRefreshAsked = false

    init() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            let event = src.data
            let critical = event.contains(.critical)
            let normal = event.contains(.normal)
            Task { @MainActor in self?.memoryEvent(critical: critical, normal: normal) }
        }
        src.resume()
        memSource = src
    }

    private func memoryEvent(critical: Bool, normal: Bool) {
        if critical {
            memoryWasCritical = true
            URLCache.shared.removeAllCachedResponses()   // suelta las portadas en caché
        } else if normal && memoryWasCritical {
            memoryWasCritical = false
            rebuild()
        }
    }

    /// Reconstruye la interfaz un instante después (cuando terminó la animación o el cambio de pantalla).
    func rebuild() {
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            renderToken = UUID()
        }
    }

    private var closeOnPlay: Bool {
        UserDefaults.standard.object(forKey: "closeOnPlay") as? Bool ?? true
    }

    var downloadingCount: Int {
        library.games.filter { !$0.isInstalled }.count
            + (epic?.jobs.filter { $0.running && $0.kind == "install" }.count ?? 0)
    }

    /// Corre el motor y devuelve su salida (JSON).
    nonisolated static func python(_ args: [String]) async -> Data {
        await withCheckedContinuation { (cont: CheckedContinuation<Data, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: kPython)
                p.arguments = ["-I", kLauncherPath] + args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do {
                    try p.run()
                } catch {
                    cont.resume(returning: Data())
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: data)
            }
        }
    }

    /// Lanza el motor desacoplado: sigue funcionando aunque cierres el launcher.
    /// macOS cierra todo lo que abrió una app cuando la app se cierra (también lo que corre «en segundo
    /// plano»): por eso cada descarga o partida corre como una tarea propia del sistema (launchd).
    nonisolated static func detached(_ args: [String], log: String) {
        try? FileManager.default.createDirectory(at: kLogsDir, withIntermediateDirectories: true)
        let logPath = kLogsDir.appendingPathComponent(log).path
        FileManager.default.createFile(atPath: logPath, contents: Data())     // empieza vacío, como antes
        if launchdTask(args, logPath: logPath) { return }
        let quoted = ([kPython, "-u", kLauncherPath] + args).map { arg -> String in
            "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "nohup " + quoted.joined(separator: " ") + " > '\(logPath)' 2>&1 < /dev/null &"]
        try? p.run()
        p.waitUntilExit()
    }

    nonisolated static let kTasksDir = kHome.appendingPathComponent("Library/Application Support/CS2Launcher/tareas")

    @discardableResult
    nonisolated static func launchctl(_ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }

    /// Crea una tarea de launchd de una sola vez. Devuelve false si no se pudo (se usa el método viejo).
    nonisolated static func launchdTask(_ args: [String], logPath: String) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: kTasksDir, withIntermediateDirectories: true)
        let domain = "gui/\(getuid())"
        // Limpia las tareas que ya terminaron (quedan cargadas en launchd sin proceso).
        let (_, list) = launchctl(["list"])
        for line in list.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count == 3, cols[2].hasPrefix("local.neoengine.tarea."), cols[0] == "-" else { continue }
            let label = String(cols[2])
            launchctl(["bootout", domain + "/" + label])
            try? fm.removeItem(at: kTasksDir.appendingPathComponent(label + ".plist"))
        }
        var env: [String: String] = [:]
        for (k, v) in ProcessInfo.processInfo.environment where !k.hasPrefix("XPC_") && !k.hasPrefix("__CF") {
            env[k] = v
        }
        env["HOME"] = kHome.path
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if env["LANG"] == nil { env["LANG"] = "es_AR.UTF-8" }
        let label = "local.neoengine.tarea.\(Int(Date().timeIntervalSince1970 * 1000))"
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [kPython, "-u", kLauncherPath] + args,
            "RunAtLoad": true,
            "KeepAlive": false,
            "AbandonProcessGroup": true,          // al terminar no se lleva puestos a Steam ni al juego
            "ProcessType": "Interactive",          // sin el freno de los procesos de fondo
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
            "WorkingDirectory": kHome.path,
            "EnvironmentVariables": env,
        ]
        let url = kTasksDir.appendingPathComponent(label + ".plist")
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              (try? data.write(to: url)) != nil else { return false }
        let (rc, _) = launchctl(["bootstrap", domain, url.path])
        if rc != 0 {
            try? fm.removeItem(at: url)
            return false
        }
        return true
    }

    func refreshAll() async {
        await refreshSetup()
        await refreshLibrary()
        await refreshStatus()
        await refreshSettings()
        await refreshSession()
        await refreshEpic()
        loaded = true
        // Lista de juegos con anti-cheat (se baja cada 3 días): en segundo plano para no demorar el inicio.
        Task {
            await refreshCompat()
            await refreshLibrary()
            await refreshEpic()
        }
    }

    func refreshLibrary() async {
        let data = await Backend.python(["--json", "library"])
        if let v = try? JSONDecoder().decode(LibraryInfo.self, from: data) { library = v }
    }

    func refreshStatus() async {
        let data = await Backend.python(["--json", "status"])
        guard let v = try? JSONDecoder().decode(StatusInfo.self, from: data) else { return }
        // Si un juego empezó mientras el launcher estaba abierto (desde acá o desde otro lado),
        // el launcher se cierra para no ocupar memoria durante la partida.
        if statusSeen && lastGameRunning == nil && v.game_running != nil && closeOnPlay {
            NSApp.terminate(nil)
        }
        statusSeen = true
        lastGameRunning = v.game_running
        status = v
        if let p = v.pending_report, !answeredReports.contains(p.id), reportFor == nil, settingsFor == nil,
           v.game_running == nil {
            reportFor = p
        }
    }

    // MARK: Ajustes por juego · reportes · ayuda

    /// Guarda ajustes de un juego. Devuelve el error (nil si salió bien).
    func gameSet(_ ref: GameRef, _ assignments: [String]) async -> String? {
        let data = await Backend.python(["--game-set", ref.key] + assignments)
        guard let r = try? JSONDecoder().decode(ActionResult.self, from: data) else {
            return "No pude guardar el ajuste."
        }
        Task {
            await refreshLibrary()
            await refreshEpic()
        }
        return r.ok ? nil : (r.errors ?? []).joined(separator: "\n")
    }

    func report(_ ref: GameRef, _ status: String) {
        Task {
            _ = await Backend.python(["--report", ref.key, status])
            await refreshLibrary()
            await refreshEpic()
            switch status {
            case "descartar": break
            case "borrar": show("\(ref.title) vuelve a «Sin probar»")
            case "reintentar": show("Listo: \(ref.title) vuelve a tus juegos para probarlo de nuevo")
            default: show("Anotado: \(ref.title)")
            }
        }
    }

    func answer(_ p: PendingReport, _ status: String) {
        answeredReports.insert(p.id)
        reportFor = nil
        report(GameRef(key: p.key, title: p.title), status)
    }

    func retry(_ ref: GameRef) {
        report(ref, "reintentar")
        settingsFor = ref
    }

    func makeShortcut(_ ref: GameRef) {
        Task {
            let data = await Backend.python(["--shortcut", ref.key])
            if let r = try? JSONDecoder().decode(ActionResult.self, from: data), r.ok, let path = r.path, !path.isEmpty {
                show(path.contains("/Desktop/") ? "Listo: «\(ref.title)» está en tu Escritorio"
                                                : "Listo: «\(ref.title)» está en Aplicaciones › Neo Launcher Juegos")
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } else {
                show("No pude crear el acceso directo")
            }
        }
    }

    func supportBundle() async {
        let data = await Backend.python(["--support-bundle"])
        if let r = try? JSONDecoder().decode(ActionResult.self, from: data), r.ok, let path = r.path, !path.isEmpty {
            show("Informe guardado: \(URL(fileURLWithPath: path).lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            show("No pude crear el informe")
        }
    }

    func refreshSettings() async {
        let data = await Backend.python(["--json", "settings"])
        if let v = try? JSONDecoder().decode([SettingItem].self, from: data) { settings = v }
    }

    func refreshSession() async {
        let data = await Backend.python(["--json", "last-session"])
        lastSession = try? JSONDecoder().decode(SessionInfo.self, from: data)
    }

    // MARK: Primer inicio y paquete para compartir

    func refreshSetup() async {
        guard pythonReady else { return }
        let data = await Backend.python(["--json", "setup"])
        if let v = try? JSONDecoder().decode(SetupInfo.self, from: data) {
            let wasReady = setup?.ready
            setup = v
            if wasReady == false && v.ready { await refreshAll() }
        }
    }

    func installPython() {
        pythonBusy = true
        pythonStatus = "Preparando…"
        Task {
            do {
                try await PythonInstaller.install { [weak self] msg in
                    Task { @MainActor in self?.pythonStatus = msg }
                }
                pythonReady = pythonAvailable()
                pythonStatus = nil
                await refreshAll()
            } catch {
                pythonStatus = "No pude preparar Python: \(error.localizedDescription)"
            }
            pythonBusy = false
        }
    }

    private func setupSoon() {
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await refreshSetup()
        }
    }

    func setupMotor(_ archive: URL) {
        // El que viene adentro de la app se lee directo; uno elegido a mano se copia antes (ver stageForTask).
        let inApp = archive.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/")
        withStaged(archive, copy: !inApp) { [self] path in
            Backend.detached(["--setup-motor", path], log: "neo_launcher_setup.log")
            show("Instalando el motor…")
            setupSoon()
        }
    }

    func setupGPTK(_ dmg: URL) {
        withStaged(dmg, copy: true) { [self] path in
            Backend.detached(["--setup-gptk", path], log: "neo_launcher_setup.log")
            show("Instalando D3DMetal…")
            setupSoon()
        }
    }

    /// Copia el archivo elegido a NeoEngine/entrada y recién ahí lanza la tarea (sin trabar la ventana).
    private func withStaged(_ url: URL, copy: Bool, then start: @escaping (String) -> Void) {
        guard copy else { start(url.path); return }
        show("Preparando «\(url.lastPathComponent)»…")
        Task {
            let staged = await Task.detached(priority: .userInitiated) { stageForTask(url) }.value
            if let staged {
                start(staged.path)
            } else {
                show("No pude leer «\(url.lastPathComponent)». Movelo a tu carpeta de usuario y elegilo de nuevo.")
            }
        }
    }

    func setupSteam() {
        Backend.detached(["--setup-steam"], log: "neo_launcher_setup.log")
        show("Instalando Steam…")
        setupSoon()
    }

    func packageForSharing() {
        Backend.detached(["--package", Bundle.main.bundlePath], log: "neo_launcher_paquete.log")
        show("Armando el paquete para compartir (unos 10 minutos)…")
        setupSoon()
    }

    /// Se llama cada 4 s: solo consulta al motor si la ventana está activa o hay descargas.
    func tick() async {
        ticks += 1
        if needsSetup || setup?.jobs.contains(where: { $0.running }) == true {
            await refreshSetup()
        }
        let busy = downloadingCount > 0
        if !NSApp.isActive && !busy && !launchPending {
            // De fondo: solo detectar (cada ~16 s) si empezó un juego, para cerrarse y liberar memoria.
            if ticks % 4 == 0 { await refreshStatus() }
            return
        }
        if busy || ticks % 3 == 0 { await refreshLibrary() }
        if ticks % 2 == 0 || launchPending { await refreshStatus() }
        if ticks % 8 == 0 { await refreshSession() }
        if epicBusy || ticks % 3 == 1 { await refreshEpic() }
    }

    private var launchPending = false

    func play(_ game: Game, hud: Bool) {
        if game.appid == kACAppID {          // su menú no anda: se elige auto y pista en Neo Launcher
            acSheet = true
            return
        }
        launchPending = true
        var args = ["--play", game.appid, "--gui"]
        if hud { args.append("--hud") }
        Backend.detached(args, log: "neo_launcher_juego.log")
        show("Abriendo \(game.displayName)…")
    }

    func acPlay(_ o: ACOptions) {
        guard let data = try? JSONEncoder().encode(o), let json = String(data: data, encoding: .utf8) else { return }
        launchPending = true
        Backend.detached(["--ac-play", json, "--gui"], log: "neo_launcher_juego.log")
        show("Abriendo Assetto Corsa…")
    }

    func install(_ appid: Int, name: String) {
        Backend.detached(["--install", String(appid), "--gui"], log: "neo_launcher_steam.log")
        show("Steam va a abrir la instalación de \(name)")
    }

    func openStore(_ appid: Int, name: String) {
        Backend.detached(["--store", String(appid), "--gui"], log: "neo_launcher_steam.log")
        show("Abriendo \(name) en Steam…")
    }

    func uninstall(_ game: Game) {
        Backend.detached(["--uninstall", game.appid, "--gui"], log: "neo_launcher_steam.log")
        show("Steam va a pedirte confirmar la desinstalación")
    }

    func openSteam() {
        Backend.detached(["--steam", "--gui"], log: "neo_launcher_steam.log")
        show("Abriendo Steam…")
    }

    func epicPause(_ app: String, title: String) {
        Backend.detached(["--epic-pause", app, "--gui"], log: "neo_launcher_epic_control.log")
        show("Pausando \(title)…")
        epicSoon()
    }

    func epicCancel(_ app: String, title: String) {
        Backend.detached(["--epic-cancel", app, "--gui"], log: "neo_launcher_epic_control.log")
        show("Cancelando la descarga de \(title)…")
        epicSoon()
    }

    /// Steam no deja pausar un juego desde afuera: se cierra Steam y se pausan sus descargas.
    func steamPause() {
        Backend.detached(["--steam-pause", "--gui"], log: "neo_launcher_steam.log")
        show("Pausando las descargas de Steam (se cierra Steam)…")
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            await refreshLibrary()
        }
    }

    func steamCancel(_ game: Game) {
        Backend.detached(["--uninstall", game.appid, "--gui"], log: "neo_launcher_steam.log")
        show("Steam te va a pedir confirmar para cancelar y borrar \(game.displayName)")
    }

    func refreshCompat() async {
        let data = await Backend.python(["--json", "compat"])
        if let v = try? JSONDecoder().decode(CompatInfo.self, from: data) { compat = v }
    }

    /// Motivo por el que un juego no puede andar con el motor (nil = puede andar).
    func blockReason(steamID: Int?, title: String) -> String? {
        if let s = steamID {
            if s == 730 { return nil }
            if let r = compat?.steam[String(s)] { return r }
            if kKernelAntiCheat.contains(s) { return "Anti-cheat: no funciona con Wine en Mac" }
            return nil
        }
        return compat?.names[normTitle(title)]
    }

    func ownsEpic(_ title: String) -> Bool {
        let n = normTitle(title)
        return epic?.games.contains { normTitle($0.title) == n } ?? false
    }

    /// Cierra Steam, Epic y juegos que quedaron colgados en el motor.
    func resetEngine() {
        Backend.detached(["--reset", "--gui"], log: "neo_launcher_reset.log")
        show("Destrabando el motor…")
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await refreshStatus()
            await refreshLibrary()
        }
    }

    func set(_ key: String, _ value: String) async {
        _ = await Backend.python(["--set", "\(key)=\(value)"])
        await refreshSettings()
    }


    // MARK: Epic Games

    var epicBusy: Bool { epic?.jobs.contains { $0.running } ?? false }

    func refreshEpic() async {
        let data = await Backend.python(["--json", "epic"])
        guard let v = try? JSONDecoder().decode(EpicInfo.self, from: data) else { return }
        epic = v
        // Descargas que se cortaron solas (Mac dormida o sin memoria, reinicio): se retoman donde quedaron,
        // una vez por cada vez que abrís el launcher.
        for j in v.jobs where j.state == "stopped" && j.kind == "install" && !resumedJobs.contains(j.key) {
            resumedJobs.insert(j.key)
            Backend.detached(["--epic-install", j.key], log: "neo_launcher_epic_descarga.log")
            show("Retomo la descarga de \(j.title ?? j.key) donde quedó")
            epicSoon()
        }
        // Con sesión iniciada: trae la lista de juegos de la cuenta la primera vez (y cada 6 horas).
        if !epicRefreshAsked && v.legendary && !v.user.isEmpty
            && Date().timeIntervalSince1970 - v.updated > 6 * 3600
            && v.job("epic-biblioteca")?.running != true {
            epicRefreshAsked = true
            Backend.detached(["--epic-refresh"], log: "neo_launcher_epic.log")
        }
    }

    /// Vuelve a leer el estado de Epic un instante después de lanzar una tarea.
    private func epicSoon() {
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await refreshEpic()
        }
    }

    func epicSetup() {
        Backend.detached(["--epic-setup", "--gui"], log: "neo_launcher_epic.log")
        show("Preparando Epic Games (alrededor de 1 minuto)…")
        epicSoon()
    }

    func epicRefresh() {
        Backend.detached(["--epic-refresh"], log: "neo_launcher_epic.log")
        show("Actualizando tus juegos de Epic…")
        epicSoon()
    }

    func epicLogin(_ code: String) async -> EpicLoginResult {
        let data = await Backend.python(["--epic-login", code])
        let r = (try? JSONDecoder().decode(EpicLoginResult.self, from: data))
            ?? EpicLoginResult(ok: false, user: nil, error: "No pude conectar con Epic. Probá de nuevo.")
        if r.ok {
            show("Sesión iniciada en Epic como \(r.user ?? "")")
            epicRefreshAsked = true
            Backend.detached(["--epic-refresh"], log: "neo_launcher_epic.log")
            epicSoon()
        }
        return r
    }

    func epicLogout() async {
        _ = await Backend.python(["--epic-logout"])
        show("Sesión de Epic cerrada")
        await refreshEpic()
    }

    var eglInstalled: Bool { epic?.egl?.installed == true }

    func epicInstall(_ app: String, title: String) {
        Backend.detached(["--epic-install", app, "--gui"], log: "neo_launcher_epic_descarga.log")
        show(eglInstalled ? "Epic Games va a abrir la instalación de \(title)" : "Descargando \(title)… lo ves en Descargas")
        epicSoon()
    }

    func epicUninstall(_ app: String, title: String, fromEGL: Bool) {
        Backend.detached(["--epic-uninstall", app, "--gui"], log: "neo_launcher_epic.log")
        show(fromEGL ? "En Epic Games: clic derecho en \(title) → Administrar → Desinstalar" : "Desinstalando \(title)…")
        epicSoon()
    }

    /// Instala el programa de Epic Games en el motor, como Steam.
    func eglInstall() {
        Backend.detached(["--egl-install", "--gui"], log: "neo_launcher_epic.log")
        show("Instalando Epic Games: la primera vez tarda unos minutos")
        epicSoon()
    }

    func eglOpen() {
        Backend.detached(["--egl-open", "--gui"], log: "neo_launcher_epic.log")
        show("Abriendo Epic Games…")
        epicSoon()
    }

    func epicPlay(_ app: String, title: String) {
        launchPending = true
        Backend.detached(["--epic-play", app, "--gui"], log: "neo_launcher_juego.log")
        show("Abriendo \(title)…")
    }

    func gtaSetup() {
        Backend.detached(["--gta-setup", "--gui"], log: "neo_launcher_epic.log")
        show("Preparando GTA V: puede abrirse algún instalador, seguilo hasta el final")
        epicSoon()
    }

    /// Fortnite en la nube. Xbox Cloud Gaming acepta teclado y mouse solo en Chrome o Edge.
    func openCloud(xbox: Bool) {
        let ws = NSWorkspace.shared
        if xbox {
            guard let url = URL(string: "https://www.xbox.com/play/games/fortnite/BT5P2X999VH2") else { return }
            if let chrome = ws.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
                ws.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration(),
                        completionHandler: nil)
            } else {
                ws.open(url)
            }
            show("Abriendo Fortnite en Xbox Cloud Gaming…")
        } else {
            let apps = ["/Applications/GeForceNOW.app", kHome.appendingPathComponent("Applications/GeForceNOW.app").path]
            if let path = apps.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                ws.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration(),
                                   completionHandler: nil)
                show("Abriendo GeForce NOW: buscá Fortnite y tocá Jugar")
            } else if let url = URL(string: "https://play.geforcenow.com/") {
                ws.open(url)
                show("Abriendo GeForce NOW en el navegador: buscá Fortnite")
            }
        }
    }

    /// Todo lo que se puede descargar: juegos de Steam y de Epic que tenés y no están en la Mac.
    var ownedItems: [OwnedItem] {
        var items: [OwnedItem] = (library.owned ?? []).filter { !kKernelAntiCheat.contains(Int($0.appid) ?? 0) }.map { g in
            OwnedItem(id: g.id, source: "Steam", key: g.appid, name: g.name, art: g.art,
                      macNative: g.mac_native, antiCheat: kKernelAntiCheat.contains(Int(g.appid) ?? 0), job: nil)
        }
        for g in epic?.games ?? [] where !g.installed && !g.cloud_only && !g.isDownloading && !g.is_gta && g.playable {
            items.append(OwnedItem(id: "epic:" + g.app_name, source: "Epic", key: g.app_name, name: g.title,
                                   art: g.art, macNative: false, antiCheat: false, job: g.job))
        }
        // GTA V tiene su propia tarjeta cuando está en la Mac; mientras solo está en tu cuenta, va acá.
        if let e = epic, e.gta.owned, !e.gta.installed, e.job(e.gta.app_name)?.running != true {
            let g = e.games.first { $0.app_name == e.gta.app_name }
            items.append(OwnedItem(id: "epic:" + e.gta.app_name, source: "Epic", key: e.gta.app_name,
                                   name: "GTA V Enhanced",
                                   art: g?.art ?? [e.gta.image].compactMap { epicImageURL($0) },
                                   macNative: false, antiCheat: false, job: e.job(e.gta.app_name)))
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func show(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if toast == message { toast = nil }
        }
    }
}

// MARK: - Tienda (API pública de Steam)

@MainActor
final class StoreModel: ObservableObject {
    @Published var query = ""
    @Published var results: [StoreGame] = []
    @Published var showingResults = false
    @Published var searching = false
    @Published var message: String?
    @Published var sections: [StoreSection] = []
    @Published var loadingCatalog = false
    @Published var catalogError: String?
    @Published var epicFree: [EpicDeal] = []
    @Published var epicDeals: [EpicDeal] = []
    private var loadedAt: Date?

    /// Precios y textos para Argentina, en español.
    private static func url(_ path: String, _ items: [URLQueryItem]) -> URL? {
        var comps = URLComponents(string: "https://store.steampowered.com/api/" + path)
        comps?.queryItems = items + [URLQueryItem(name: "cc", value: "AR"), URLQueryItem(name: "l", value: "spanish")]
        return comps?.url
    }

    /// Descarga sin lanzar errores: nil si no hay conexión o Steam responde mal.
    nonisolated static func fetch(_ url: URL?) async -> Data? {
        guard let url = url else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Mozilla/5.0 (Macintosh; Apple Silicon) NeoLauncher/1.1", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req) else { return nil }
        let (data, response) = result
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }

    func loadIfNeeded() async {
        if let t = loadedAt, Date().timeIntervalSince(t) < 1800, !sections.isEmpty { return }
        await loadCatalog()
    }

    func loadCatalog() async {
        guard !loadingCatalog else { return }
        loadingCatalog = true
        catalogError = nil
        var light = kLightGames.map { StoreGame(id: $0.0, name: $0.1, windows: true) }
        let ids = light.map { String($0.id) }.joined(separator: ",")
        let featuredURL = StoreModel.url("featuredcategories/", [])
        let pricesURL = StoreModel.url("appdetails", [
            URLQueryItem(name: "appids", value: ids),
            URLQueryItem(name: "filters", value: "price_overview"),
        ])
        async let featuredData = StoreModel.fetch(featuredURL)
        async let pricesData = StoreModel.fetch(pricesURL)
        async let epicFreeData = StoreModel.fetch(EpicStoreAPI.freeURL)
        async let epicDealsData = StoreModel.fetch(EpicStoreAPI.dealsURL)
        let (featured, prices, freeData, dealsData) = await (featuredData, pricesData, epicFreeData, epicDealsData)
        epicFree = freeData.map(EpicStoreAPI.parseFree) ?? []
        epicDeals = dealsData.map(EpicStoreAPI.parseDeals) ?? []

        var parsed = featured.map(StoreModel.parseFeatured) ?? []
        if let prices = prices { StoreModel.applyPrices(prices, to: &light) }
        let lightSection = StoreSection(id: "light", title: "Livianos, ideales para tu Mac",
                                        subtitle: "Cómodos con 8 GB de memoria",
                                        icon: "leaf.fill", games: light)
        parsed.insert(lightSection, at: min(2, parsed.count))
        sections = parsed
        if featured == nil {
            catalogError = "No pude conectar con la tienda de Steam. Revisá la conexión a internet y tocá Reintentar."
        } else {
            loadedAt = Date()
        }
        loadingCatalog = false
    }

    nonisolated static func parseFeatured(_ data: Data) -> [StoreSection] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let wanted: [(String, String, String, String)] = [
            ("specials", "Ofertas", "Descuentos de esta semana", "tag.fill"),
            ("top_sellers", "Más vendidos", "Lo más comprado en Steam ahora", "flame.fill"),
            ("new_releases", "Novedades", "Lanzamientos recientes", "sparkles"),
        ]
        var out: [StoreSection] = []
        for (key, title, subtitle, icon) in wanted {
            guard let cat = root[key] as? [String: Any],
                  let items = cat["items"] as? [[String: Any]] else { continue }
            var seen = Set<Int>()
            var games: [StoreGame] = []
            for it in items {
                guard let id = jsonInt(it["id"]), let name = it["name"] as? String, !name.isEmpty else { continue }
                if let type = jsonInt(it["type"]), type != 0 { continue }     // solo juegos, no paquetes ni hardware
                if jsonBool(it["windows_available"]) == false { continue }
                if kHardware.contains(where: { name.hasPrefix($0) }) { continue }   // Steam Machine, Deck…
                if !seen.insert(id).inserted { continue }
                var g = StoreGame(id: id, name: name)
                g.finalCents = jsonInt(it["final_price"])
                g.originalCents = jsonInt(it["original_price"])
                g.discount = jsonInt(it["discount_percent"]) ?? 0
                g.currency = it["currency"] as? String
                g.windows = jsonBool(it["windows_available"])
                g.mac = jsonBool(it["mac_available"])
                if let s = (it["header_image"] as? String) ?? (it["large_capsule_image"] as? String) {
                    g.image = URL(string: s)
                }
                games.append(g)
                if games.count == 12 { break }
            }
            if !games.isEmpty {
                out.append(StoreSection(id: key, title: title, subtitle: subtitle, icon: icon, games: games))
            }
        }
        return out
    }

    nonisolated static func applyPrices(_ data: Data, to games: inout [StoreGame]) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        for i in games.indices {
            guard let entry = root[String(games[i].id)] as? [String: Any],
                  jsonBool(entry["success"]) == true else { continue }
            if let d = entry["data"] as? [String: Any], let p = d["price_overview"] as? [String: Any] {
                games[i].finalCents = jsonInt(p["final"])
                games[i].originalCents = jsonInt(p["initial"])
                games[i].discount = jsonInt(p["discount_percent"]) ?? 0
                games[i].currency = p["currency"] as? String
            } else {
                games[i].finalCents = 0      // Steam no da precio: es gratis
            }
        }
    }

    nonisolated static func parseSearch(_ data: Data) -> [StoreGame]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let items = root["items"] as? [[String: Any]] ?? []
        var out: [StoreGame] = []
        for it in items {
            guard let id = jsonInt(it["id"]), let name = it["name"] as? String else { continue }
            var g = StoreGame(id: id, name: name)
            if let p = it["price"] as? [String: Any] {
                g.finalCents = jsonInt(p["final"])
                g.originalCents = jsonInt(p["initial"])
                g.currency = p["currency"] as? String
                if let f = g.finalCents, let o = g.originalCents, o > f, o > 0 {
                    g.discount = Int((Double(o - f) / Double(o) * 100).rounded())
                }
            }
            if let pl = it["platforms"] as? [String: Any] {
                g.windows = jsonBool(pl["windows"])
                g.mac = jsonBool(pl["mac"])
            }
            out.append(g)
        }
        return out
    }

    func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            clearSearch()
            return
        }
        searching = true
        showingResults = true
        message = nil
        let data = await StoreModel.fetch(StoreModel.url("storesearch/", [URLQueryItem(name: "term", value: q)]))
        if let data = data, let found = StoreModel.parseSearch(data) {
            results = found
            if found.isEmpty { message = "No encontré juegos con ese nombre." }
        } else {
            results = []
            message = "No pude conectar con la tienda de Steam."
        }
        searching = false
    }

    func clearSearch() {
        query = ""
        results = []
        message = nil
        showingResults = false
    }
}

// MARK: - App

@main
struct NeoLauncherApp: App {
    init() {
        syncBundledEngineScripts()       // la app que se reparte trae el motor y sus scripts adentro
    }

    @StateObject private var backend = Backend()
    @StateObject private var store = StoreModel()

    var body: some Scene {
        WindowGroup("Neo Launcher") {
            ContentView()
                .environmentObject(backend)
                .environmentObject(store)
                .frame(minWidth: 1000, minHeight: 660)
                .preferredColorScheme(.dark)
                .tint(kAccent)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Button("Recargar vista") { backend.rebuild() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandMenu("Jugar") {
                ForEach(backend.library.games.filter { $0.isInstalled && $0.playable }) { g in
                    Button(g.displayName) { backend.play(g, hud: false) }
                }
                ForEach(backend.epic?.games.filter { $0.installed && $0.playable } ?? []) { g in
                    Button(g.title + " (Epic)") { backend.epicPlay(g.app_name, title: g.title) }
                }
                Divider()
                Menu("Ajustes del juego") {
                    ForEach(backend.library.games.filter { $0.isInstalled }) { g in
                        Button(g.displayName + "…") { backend.settingsFor = g.ref }
                    }
                    ForEach(backend.epic?.games.filter { $0.installed && !$0.cloud_only } ?? []) { g in
                        Button(g.title + " (Epic)…") { backend.settingsFor = g.ref }
                    }
                }
                Menu("Crear acceso directo en el Escritorio") {
                    ForEach(backend.library.games.filter { $0.isInstalled && $0.playable }) { g in
                        Button(g.displayName) { backend.makeShortcut(g.ref) }
                    }
                    ForEach(backend.epic?.games.filter { $0.installed && $0.playable && !$0.cloud_only } ?? []) { g in
                        Button(g.title + " (Epic)") { backend.makeShortcut(g.ref) }
                    }
                }
            }
            CommandMenu("Motor") {
                Button("Destrabar motor") { backend.resetEngine() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Divider()
                Button("Abrir Steam") { backend.openSteam() }
                Button("Abrir Epic Games") { backend.eglOpen() }
                Divider()
                Button("Crear informe de problema") { Task { await backend.supportBundle() } }
            }
        }
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case library = "Biblioteca"
    case store = "Tienda"
    case downloads = "Descargas"
    case performance = "Rendimiento"
    case settings = "Ajustes"

    var id: Pane { self }
    var icon: String {
        switch self {
        case .library: return "square.grid.2x2.fill"
        case .store: return "bag.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .performance: return "speedometer"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var backend: Backend
    @State private var pane: Pane? = .library
    private let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label(p.rawValue, systemImage: p.icon)
                    .badge(p == .downloads ? backend.downloadingCount : 0)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .top) { SidebarHeader() }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    SidebarDonate()
                    SidebarStatus()
                }
            }
        } detail: {
            ZStack(alignment: .bottom) {
                Group {
                    if backend.needsSetup && pane != .settings {
                        SetupView()
                    } else {
                        switch pane ?? .library {
                        case .library: LibraryView()
                        case .store: StoreView()
                        case .downloads: DownloadsView()
                        case .performance: PerformanceView()
                        case .settings: SettingsView()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)

                if let t = backend.toast {
                    ToastView(text: t)
                        .padding(.bottom, 26)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.3), value: backend.toast)
        }
        .id(backend.renderToken)
        .sheet(item: $backend.settingsFor) { ref in
            GameSettingsSheet(ref: ref).environmentObject(backend)
        }
        .background(
            Color.clear.sheet(isPresented: $backend.acSheet) {
                ACSheet().environmentObject(backend)
            }
        )
        .background(
            Color.clear.sheet(item: $backend.reportFor) { p in
                ReportSheet(pending: p).environmentObject(backend)
            }
        )
        .task { await backend.refreshAll() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            backend.rebuild()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            backend.rebuild()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            backend.rebuild()
        }
        .onReceive(timer) { _ in
            Task { await backend.tick() }
        }
    }
}

// MARK: - Barra lateral

struct SidebarHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            // El logo es el mismo ícono de la app (AppIcon.icns), así no hay dos versiones distintas.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Neo Launcher").font(.headline)
                Text("NeoEngine").font(.caption2).foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

/// Botón para donar, siempre visible abajo en la barra lateral. Abre Cafecito en el navegador.
struct SidebarDonate: View {
    @State private var hover = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(kDonateURL)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "heart.fill")
                    .foregroundColor(kDonatePink)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Apoyar Neo Launcher").font(.caption.weight(.semibold))
                    Text("Invitame un cafecito").font(.caption2).foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9).fill(kDonatePink.opacity(hover ? 0.17 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(kDonatePink.opacity(0.3), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Abre la página de donaciones de Neo Launcher (Cafecito) en el navegador")
        .accessibilityLabel("Apoyar Neo Launcher con una donación")
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }
}

struct SidebarStatus: View {
    @EnvironmentObject var backend: Backend

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(backend.library.steam_running ? Color.green : Color.gray).frame(width: 7, height: 7)
                Text(backend.library.steam_running ? "Steam activo" : "Steam cerrado").font(.caption)
            }
            if let s = backend.status {
                if !s.engine.isEmpty {
                    Text("\(s.engine) · D3DMetal \(s.d3dmetal)").font(.caption2).foregroundColor(.secondary)
                }
                MemoryPill(pressure: s.pressure, swapMB: s.swap_mb)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func pressureColor(_ p: Int?) -> Color {
    switch p ?? 1 {
    case 1: return .green
    case 2: return .orange
    default: return .red
    }
}

func pressureText(_ p: Int?) -> String {
    switch p ?? 1 {
    case 1: return "Normal"
    case 2: return "Justa"
    default: return "Crítica"
    }
}

struct MemoryPill: View {
    let pressure: Int?
    let swapMB: Double?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "memorychip").foregroundColor(pressureColor(pressure))
            Text("Memoria \(pressureText(pressure).lowercased())").font(.caption2)
            if let sw = swapMB, sw > 64 {
                Text(String(format: "· swap %.1f GB", sw / 1024)).font(.caption2).foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Piezas comunes

struct SteamArt: View {
    let urls: [URL]
    @State var index = 0

    var body: some View {
        AsyncImage(url: index < urls.count ? urls[index] : nil) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fill)
            case .failure:
                placeholder.onAppear {
                    if index < urls.count - 1 { index += 1 }
                }
            default:
                placeholder
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            Theme.card
            Image(systemName: "gamecontroller.fill").font(.largeTitle).foregroundColor(.secondary)
        }
    }
}

struct Chip: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

struct PlayButton: View {
    let title: String
    var disabled: Bool = false
    let action: () -> Void
    @State var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "play.fill")
                Text(title).font(.system(size: 15, weight: .heavy))
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 13)
            .foregroundColor(.black)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(disabled ? Color.gray.opacity(0.5) : kAccent)
            )
            .shadow(color: kAccent.opacity(hover && !disabled ? 0.55 : 0.2), radius: hover ? 16 : 6)
            .scaleEffect(hover && !disabled ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

struct DownloadBadge: View {
    let game: Game

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = game.progress {
                ProgressView(value: min(max(p, 0), 1)).frame(width: 160)
                Text(String(format: "%@ · %.0f%%", game.stateLabel, p * 100)).font(.caption).foregroundColor(.secondary)
            } else {
                ProgressView().controlSize(.small)
                Text(game.stateLabel).font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.ultraThickMaterial, in: Capsule())
            .overlay(Capsule().stroke(kAccent.opacity(0.5)))
            .shadow(radius: 10)
    }
}

struct Banner: View {
    let icon: String
    let text: String
    var color: Color = .orange

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Biblioteca

struct LibraryView: View {
    @EnvironmentObject var backend: Backend
    @AppStorage("closeOnPlay") private var closeOnPlay = true
    @AppStorage("hud") private var hud = false

    private var cs2: Game? { backend.library.games.first(where: { $0.isCS2 }) }
    /// GTA va en «Tus juegos» cuando está en la Mac o bajándose; si solo está en tu cuenta, en «Para descargar».
    private var showGTA: Bool {
        guard let e = backend.epic else { return false }
        return e.gta.installed || e.job(e.gta.app_name)?.running == true || e.job("gta-setup")?.running == true
    }
    private var others: [Game] { backend.library.games.filter { !$0.isCS2 && $0.playable } }
    private var epicInstalled: [EpicGame] { backend.epic?.games.filter { $0.installed && !$0.is_gta && $0.playable } ?? [] }
    private var notPlayableSteam: [Game] { backend.library.games.filter { $0.isInstalled && !$0.playable } }
    private var notPlayableEpic: [EpicGame] { backend.epic?.games.filter { $0.installed && !$0.playable } ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if let err = backend.library.errors.first {
                    Banner(icon: "exclamationmark.triangle.fill", text: err)
                }
                if let s = backend.status, s.low_power || s.on_battery {
                    Banner(icon: "bolt.fill",
                           text: s.low_power ? "Modo de bajo consumo activo: limita CPU y GPU. Desactivalo para jugar."
                                             : "Estás a batería: conectá el cargador para el mejor rendimiento.",
                           color: s.low_power ? .orange : kAccent)
                }
                if cs2 != nil || showGTA || !others.isEmpty || !epicInstalled.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Tus juegos").font(.title2.bold())
                        Spacer()
                        Toggle("HUD de FPS", isOn: $hud).toggleStyle(.switch).controlSize(.small)
                            .help("Muestra FPS, memoria y tiempo de cada cuadro en todos los juegos. Para uno solo: «Ajustes del juego…» en su menú.")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 18, alignment: .top)], spacing: 18) {
                        if let cs2 {
                            GameCard(game: cs2) { play(cs2) }
                        }
                        if let e = backend.epic, showGTA {
                            GTACard(gta: e.gta, freeGB: e.free_gb, installJob: e.job(e.gta.app_name),
                                    setupJob: e.job("gta-setup"), closeOnPlay: closeOnPlay)
                        }
                        ForEach(others) { g in
                            GameCard(game: g) { play(g) }
                        }
                        ForEach(epicInstalled) { g in
                            EpicGameCard(game: g, closeOnPlay: closeOnPlay)
                        }
                    }
                }
                if !notPlayableSteam.isEmpty || !notPlayableEpic.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Instalados que no funcionan con tu motor").font(.headline)
                        ForEach(notPlayableSteam) { g in
                            notPlayableRow(g.displayName, reason: g.blocked ?? "", retry: g.retry == true ? g.ref : nil) {
                                backend.uninstall(g)
                            }
                        }
                        ForEach(notPlayableEpic) { g in
                            notPlayableRow(g.title, reason: g.blocked ?? "", retry: g.retry == true ? g.ref : nil) {
                                backend.epicUninstall(g.app_name, title: g.title, fromEGL: g.fromEGL)
                            }
                        }
                    }
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Text("En la nube").font(.title2.bold())
                FortniteCard()
                if backend.loaded {
                    OwnedSection()
                }
            }
            .padding(28)
        }
    }

    private func notPlayableRow(_ name: String, reason: String, retry: GameRef?,
                                uninstall: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "xmark.octagon.fill").foregroundColor(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.callout.weight(.semibold))
                Text(reason).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if let retry {
                Button("Probar de nuevo…") { backend.retry(retry) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .help("Vuelve a tus juegos y abre sus ajustes para probar otra configuración")
            }
            Button("Desinstalar", action: uninstall).buttonStyle(.bordered).controlSize(.small)
        }
    }

    private func play(_ g: Game) {
        backend.play(g, hud: hud)
        if closeOnPlay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { NSApp.terminate(nil) }
        }
    }
}

struct GameCard: View {
    let game: Game
    let onPlay: () -> Void
    @EnvironmentObject var backend: Backend
    @State var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SteamArt(urls: steamArt(game.appid, "header.jpg"))
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .clipped()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(game.displayName).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    if let c = game.compat { CompatPill(badge: c) }
                }
                HStack {
                    if game.isInstalled {
                        Button(action: onPlay) {
                            Label("Jugar", systemImage: "play.fill").font(.callout.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(backend.status?.game_running == game.appid)
                    } else {
                        DownloadBadge(game: game)
                    }
                    Spacer()
                    Menu {
                        if game.isInstalled {
                            GameExtraMenu(ref: game.ref, backend: backend)
                            Divider()
                        }
                        Button("Desinstalar…", role: .destructive) { backend.uninstall(game) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 30)
                }
                Text(String(format: "%.1f GB · %@", game.size_gb, game.stateLabel))
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding(12)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(hover ? kAccent.opacity(0.6) : Theme.stroke))
        .scaleEffect(hover ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
    }
}

// MARK: - Tienda

struct StoreView: View {
    @EnvironmentObject var backend: Backend
    @EnvironmentObject var store: StoreModel
    private let grid = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tienda").font(.largeTitle.bold())
                    Text("Juegos de Steam y Epic que pueden andar con tu motor: los que tienen anti-cheat que bloquea Wine no aparecen.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                searchBar
                if store.showingResults {
                    resultsView
                } else {
                    catalogView
                }
            }
            .padding(28)
        }
        .task { await store.loadIfNeeded() }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Buscar en Steam…", text: $store.query)
                    .textFieldStyle(.plain)
                    .onSubmit { Task { await store.search() } }
                if !store.query.isEmpty || store.showingResults {
                    Button { store.clearSearch() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Volver a la tienda")
                }
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Button("Buscar") { Task { await store.search() } }
                .buttonStyle(.borderedProminent)
                .disabled(store.query.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder
    private var resultsView: some View {
        HStack {
            Button { store.clearSearch() } label: { Label("Volver a la tienda", systemImage: "chevron.left") }
                .buttonStyle(.bordered)
            Spacer()
        }
        if store.searching {
            ProgressView("Buscando…").frame(maxWidth: .infinity).padding(.top, 30)
        } else if let m = store.message {
            Text(m).foregroundColor(.secondary).frame(maxWidth: .infinity).padding(.top, 30)
        } else {
            LazyVGrid(columns: grid, alignment: .leading, spacing: 14) {
                ForEach(store.results.filter(playable)) { game in
                    StoreCard(game: game, owned: owns(game))
                }
            }
        }
    }

    @ViewBuilder
    private var catalogView: some View {
        if let err = store.catalogError {
            HStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark").font(.title2).foregroundColor(.orange)
                Text(err).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reintentar") { Task { await store.loadCatalog() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.loadingCatalog)
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        if store.loadingCatalog && store.sections.isEmpty {
            ProgressView("Cargando la tienda…").frame(maxWidth: .infinity).padding(.top, 40)
        }
        ForEach(store.sections.prefix(1)) { section in
            steamSection(section)
        }
        let free = store.epicFree.filter { backend.blockReason(steamID: nil, title: $0.title) == nil }
        if !free.isEmpty {
            header("gift.fill", "Gratis en Epic", "Juegos gratis de la semana: se quedan en tu cuenta para siempre")
            LazyVGrid(columns: grid, alignment: .leading, spacing: 14) {
                ForEach(free) { d in
                    EpicDealCard(deal: d, owned: backend.ownsEpic(d.title))
                }
            }
        }
        let deals = Array(store.epicDeals.filter {
            backend.blockReason(steamID: $0.steamAppID, title: $0.title) == nil && !$0.free
        }.prefix(12))
        if !deals.isEmpty {
            header("tag.fill", "Ofertas de Epic", "Los mejores descuentos (precios de referencia de EE.UU.; el final lo ves en Epic)")
            LazyVGrid(columns: grid, alignment: .leading, spacing: 14) {
                ForEach(deals) { d in
                    EpicDealCard(deal: d, owned: backend.ownsEpic(d.title))
                }
            }
        }
        ForEach(store.sections.dropFirst()) { section in
            steamSection(section)
        }
    }

    private func header(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundColor(kAccent)
            Text(title).font(.title2.bold())
            Text(subtitle).font(.callout).foregroundColor(.secondary)
            Spacer()
        }
        .padding(.top, 6)
    }

    private func steamSection(_ section: StoreSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header(section.icon, section.title, section.subtitle)
            LazyVGrid(columns: grid, alignment: .leading, spacing: 14) {
                ForEach(section.games.filter(playable)) { game in
                    StoreCard(game: game, owned: owns(game))
                }
            }
        }
    }

    /// Solo juegos que pueden andar con el motor (sin anti-cheat que bloquee Wine).
    private func playable(_ g: StoreGame) -> Bool {
        backend.blockReason(steamID: g.id, title: g.name) == nil
    }

    private func owns(_ game: StoreGame) -> Bool {
        backend.library.games.contains { $0.appid == String(game.id) }
            || (backend.library.owned ?? []).contains { $0.appid == String(game.id) }
    }
}

struct StoreCard: View {
    let game: StoreGame
    let owned: Bool
    @EnvironmentObject var backend: Backend
    @State var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .overlay { SteamArt(urls: game.art) }
                .overlay(alignment: .topLeading) {
                    if game.discount > 0 {
                        Text("-\(game.discount)%")
                            .font(.caption.weight(.heavy))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.85), in: Capsule())
                            .foregroundColor(.black)
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(game.name).font(.headline).lineLimit(1).help(game.name)
            HStack(spacing: 6) {
                if let o = game.originalText {
                    Text(o).font(.caption).strikethrough().foregroundColor(.secondary)
                }
                if let p = game.priceText {
                    Text(p).font(.callout.weight(.semibold))
                }
                Spacer(minLength: 0)
                if game.mac == true { Chip("Mac nativo") }
            }
            if game.antiCheat {
                Label("Anti-cheat: no funciona con Wine", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundColor(.yellow)
            }
            Spacer(minLength: 0)
            action
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(hover ? kAccent.opacity(0.5) : Theme.stroke))
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
    }

    @ViewBuilder
    private var action: some View {
        if owned {
            Label("En tu biblioteca", systemImage: "checkmark.circle.fill")
                .font(.callout).foregroundColor(.green)
        } else if game.isFree {
            Button { backend.install(game.id, name: game.name) } label: {
                Label("Instalar", systemImage: "arrow.down.circle.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button { backend.openStore(game.id, name: game.name) } label: {
                Label("Ver en Steam", systemImage: "cart.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }
}

// MARK: - Epic Games

struct SourceBadge: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.heavy))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(text == "Epic" ? Color.black.opacity(0.75) : Color(red: 0.09, green: 0.2, blue: 0.36).opacity(0.85),
                        in: Capsule())
            .foregroundColor(.white)
            .padding(8)
    }
}

struct JobBadge: View {
    let job: EpicJob

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = job.progress {
                ProgressView(value: min(max(p, 0), 1)).frame(maxWidth: 220)
                Text(progressText(p)).font(.caption).foregroundColor(.secondary).lineLimit(1)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(job.text ?? "Preparando…").font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func progressText(_ p: Double) -> String {
        var parts = [String(format: "%.0f%%", p * 100)]
        if let s = job.speed, !s.isEmpty { parts.append(s) }
        if let e = job.eta, !e.isEmpty, p < 1 { parts.append("faltan " + e) }
        return parts.joined(separator: " · ")
    }
}

struct EpicGameCard: View {
    let game: EpicGame
    let closeOnPlay: Bool
    @EnvironmentObject var backend: Backend
    @State var hover = false
    @State var confirmUninstall = false

    private var running: Bool { backend.status?.game_running == "epic:" + game.app_name }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .overlay { SteamArt(urls: game.art) }
                .overlay(alignment: .topLeading) { SourceBadge("Epic") }
                .clipped()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(game.title).font(.headline).lineLimit(1).help(game.title)
                    Spacer(minLength: 0)
                    if game.installed, let c = game.compat { CompatPill(badge: c) }
                }
                HStack {
                    if let j = game.job, j.running {
                        JobBadge(job: j)
                    } else if game.isDownloading {
                        ProgressView().controlSize(.small)
                        Text("Descargando en Epic Games").font(.caption).foregroundColor(.secondary)
                        Button("Ver") { backend.eglOpen() }.controlSize(.small)
                    } else if game.installed {
                        Button { play() } label: {
                            Label(running ? "En partida" : "Jugar", systemImage: "play.fill").font(.callout.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(running)
                    } else {
                        Button { backend.epicInstall(game.app_name, title: game.title) } label: {
                            Label("Descargar", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                    if game.installed {
                        Menu {
                            GameExtraMenu(ref: game.ref, backend: backend)
                            Divider()
                            Button("Desinstalar…", role: .destructive) { confirmUninstall = true }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 30)
                    }
                }
                HStack(spacing: 6) {
                    Text(game.installed ? String(format: "%.1f GB · Epic Games", game.size_gb) : "Epic Games")
                    if game.installed && game.cloud_saves == true {
                        Label("Nube", systemImage: "icloud").help("Tus partidas se sincronizan con la nube de Epic")
                    }
                }
                .font(.caption).foregroundColor(.secondary)
                if let j = game.job, j.failed, let m = j.text {
                    Text(m).font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(hover ? kAccent.opacity(0.6) : Theme.stroke))
        .scaleEffect(hover ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .confirmationDialog("¿Desinstalar \(game.title)?", isPresented: $confirmUninstall) {
            Button(game.fromEGL ? "Abrir Epic Games" : "Desinstalar", role: .destructive) {
                backend.epicUninstall(game.app_name, title: game.title, fromEGL: game.fromEGL)
            }
        } message: {
            Text(game.fromEGL ? "Este juego lo instaló el programa de Epic: se desinstala desde ahí (clic derecho → Administrar → Desinstalar)."
                              : "Se borran los archivos del juego de tu Mac. Lo podés volver a descargar cuando quieras.")
        }
    }

    private func play() {
        if game.is_gta && backend.epic?.gta.ready != true {
            backend.show("Primero tocá «Preparar» en la tarjeta de GTA V de la Biblioteca")
            return
        }
        backend.epicPlay(game.app_name, title: game.title)
        if closeOnPlay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { NSApp.terminate(nil) }
        }
    }
}

struct FortniteCard: View {
    @EnvironmentObject var backend: Backend

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ZStack {
                LinearGradient(colors: [Color(red: 0.36, green: 0.2, blue: 0.85), Color(red: 0.1, green: 0.55, blue: 0.95)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "cloud.fill").font(.system(size: 40, weight: .bold)).foregroundColor(.white.opacity(0.9))
            }
            .frame(width: 150, height: 100)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Fortnite").font(.title3.bold())
                    Chip("En la nube")
                }
                Text("Su anti-cheat no deja correrlo con Wine y Epic no tiene versión para Mac, así que se juega en la nube: el juego corre en un servidor y a tu Mac llega el video. Casi no usa memoria.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button { backend.openCloud(xbox: true) } label: {
                        Label("Xbox Cloud Gaming", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Button { backend.openCloud(xbox: false) } label: {
                        Label("GeForce NOW", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                }
                Text("Xbox: gratis con una cuenta de Microsoft, con límite de tiempo por sesión; con teclado y mouse se abre en Chrome. GeForce NOW: el plan gratis tiene fila de espera y sesiones cortas.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.stroke))
    }
}

struct GTAStep: Identifiable {
    let id: String
    let label: String
}

let kGTASteps = [
    GTAStep(id: "bottle", label: "Botella"),
    GTAStep(id: "vc64", label: "Visual C++ 64"),
    GTAStep(id: "vc86", label: "Visual C++ 32"),
    GTAStep(id: "rockstar", label: "Rockstar Launcher"),
    GTAStep(id: "socialclub", label: "Social Club"),
]

/// GTA V en la biblioteca: misma tarjeta chica que los demás juegos, con su preparación resumida.
struct GTACard: View {
    let gta: GTAInfo
    let freeGB: Double
    let installJob: EpicJob?
    let setupJob: EpicJob?
    let closeOnPlay: Bool
    @EnvironmentObject var backend: Backend
    @State var hover = false
    @State var confirmUninstall = false

    private var steps: [GTAStep] { kGTASteps }
    private var running: Bool { backend.status?.game_running == "epic:" + gta.app_name }
    private var stepsDone: Int { steps.filter { gta.steps[$0.id] == true }.count }
    private var lowSpace: Bool { !gta.installed && freeGB < Double(gta.size_gb) + 5 }
    private var epicGame: EpicGame? { backend.epic?.games.first { $0.is_gta } }
    private var ref: GameRef { epicGame?.ref ?? GameRef(key: "epic:" + gta.app_name, title: "GTA V Enhanced") }
    private var setupRunning: Bool { setupJob?.running == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .overlay { art }
                .overlay(alignment: .topLeading) { SourceBadge("Epic") }
                .clipped()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("GTA V Enhanced").font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    if gta.installed, let c = epicGame?.compat { CompatPill(badge: c) }
                }
                HStack {
                    actions
                    Spacer(minLength: 0)
                    if gta.owned && !(installJob?.running == true) {
                        Menu { menuItems } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton)
                            .frame(width: 30)
                    }
                }
                Text(statusLine)
                    .font(.caption).foregroundColor(lowSpace ? .orange : .secondary)
                    .lineLimit(1)
                    .help(stepsHelp)
                if let m = note {
                    Text(m).font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(hover ? kAccent.opacity(0.6) : Theme.stroke))
        .scaleEffect(hover ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .confirmationDialog("¿Desinstalar GTA V?", isPresented: $confirmUninstall) {
            Button(epicGame?.fromEGL == true ? "Abrir Epic Games" : "Desinstalar", role: .destructive) {
                backend.epicUninstall(gta.app_name, title: "GTA V Enhanced", fromEGL: epicGame?.fromEGL ?? false)
            }
        } message: {
            Text(epicGame?.fromEGL == true
                 ? "Este juego lo instaló el programa de Epic: se desinstala desde ahí (clic derecho → Administrar → Desinstalar)."
                 : "Se borran los archivos del juego de tu Mac. Lo podés volver a descargar cuando quieras.")
        }
    }

    @ViewBuilder
    private var art: some View {
        if let u = epicImageURL(gta.image) {
            SteamArt(urls: [u])
        } else {
            LinearGradient(colors: [Color(red: 0.12, green: 0.32, blue: 0.2), Color(red: 0.05, green: 0.08, blue: 0.1)],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
        }
    }

    /// Un solo botón, el del paso que sigue: descargar → preparar → jugar.
    @ViewBuilder
    private var actions: some View {
        if !gta.owned {
            Text("No está en tu cuenta de Epic").font(.caption).foregroundColor(.secondary)
        } else if let j = installJob, j.running {
            JobBadge(job: j)
        } else if let j = setupJob, j.running {
            JobBadge(job: j)
        } else if !gta.installed {
            Button { backend.epicInstall(gta.app_name, title: "GTA V Enhanced") } label: {
                Label(String(format: "Descargar (%.0f GB)", gta.size_gb), systemImage: "arrow.down.circle.fill")
                    .font(.callout.bold())
            }
            .buttonStyle(.borderedProminent)
        } else if !gta.ready {
            Button { backend.gtaSetup() } label: {
                Label("Preparar", systemImage: "wrench.and.screwdriver.fill").font(.callout.bold())
            }
            .buttonStyle(.borderedProminent)
            .help("Instala en tu motor Visual C++, Rockstar Games Launcher y Social Club")
        } else {
            Button { play() } label: {
                Label(running ? "En partida" : "Jugar", systemImage: "play.fill").font(.callout.bold())
            }
            .buttonStyle(.borderedProminent)
            .disabled(running)
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        if gta.installed {
            GameExtraMenu(ref: ref, backend: backend)
            Divider()
        }
        if !setupRunning {
            Button(stepsDone == steps.count ? "Preparar GTA V de nuevo" : "Preparar GTA V") { backend.gtaSetup() }
        }
        if gta.installed {
            Divider()
            Button("Desinstalar…", role: .destructive) { confirmUninstall = true }
        }
    }

    private var statusLine: String {
        if !gta.installed {
            return String(format: "Epic Games · %.0f GB libres", freeGB)
        }
        let size = String(format: "%.1f GB · Epic Games", gta.size_gb)
        return gta.ready ? size : size + " · preparado \(stepsDone) de \(steps.count)"
    }

    private var stepsHelp: String {
        ([(gta.installed, "Juego descargado")] + steps.map { (gta.steps[$0.id] == true, $0.label) })
            .map { ($0.0 ? "✓ " : "○ ") + $0.1 }
            .joined(separator: "\n")
    }

    private var note: String? {
        if let j = installJob, j.failed, let m = j.text { return m }
        if let j = setupJob, !j.running, let m = j.text { return m }
        if lowSpace && gta.owned {
            return String(format: "Necesita unos %.0f GB y tenés %.0f GB libres: liberá unos %.0f GB antes de descargarlo.",
                          gta.size_gb, freeGB, max(1, gta.size_gb + 5 - freeGB))
        }
        if gta.installed && !gta.ready && !setupRunning {
            return "Tocá «Preparar»: si se abre un instalador de Rockstar o Social Club, seguilo hasta el final."
        }
        return nil
    }

    private func play() {
        backend.epicPlay(gta.app_name, title: "GTA V")
        if closeOnPlay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { NSApp.terminate(nil) }
        }
    }
}

/// Inicio de sesión de Epic dentro del launcher: cuando Epic muestra el código, lo toma solo.
struct EpicLoginWeb: NSViewRepresentable {
    let url: URL
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        web.load(URLRequest(url: url))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        var done = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !done, let page = webView.url?.absoluteString, page.contains("/id/api/redirect") else { return }
            webView.evaluateJavaScript("document.body.innerText") { [weak self] result, _ in
                guard let self = self, !self.done, let text = result as? String,
                      let code = Coordinator.code(in: text) else { return }
                self.done = true
                self.onCode(code)
            }
        }

        static func code(in text: String) -> String? {
            guard let r = text.range(of: #""authorizationCode"\s*:\s*"[0-9a-fA-F]{32}""#, options: .regularExpression)
            else { return nil }
            return String(text[r]).components(separatedBy: "\"").first { $0.count == 32 }
        }
    }
}

struct EpicLoginSheet: View {
    let url: URL
    @EnvironmentObject var backend: Backend
    @Environment(\.dismiss) private var dismiss
    @State var manual = ""
    @State var working = false
    @State var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "person.crop.circle.badge.checkmark").foregroundColor(kAccent)
                Text("Iniciar sesión en Epic Games").font(.headline)
                Spacer()
                Button("Cerrar") { dismiss() }
            }
            .padding(14)
            ZStack {
                EpicLoginWeb(url: url) { code in submit(code) }
                if working {
                    Color.black.opacity(0.55)
                    ProgressView("Conectando tu cuenta…")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if let e = error {
                    Text(e).font(.callout).foregroundColor(.orange)
                }
                HStack {
                    TextField("¿Epic te mostró un código? Pegalo acá", text: $manual)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submit(manual) }
                    Button("Usar código") { submit(manual) }
                        .disabled(manual.trimmingCharacters(in: .whitespaces).isEmpty || working)
                }
                // A veces Epic no deja iniciar sesión dentro de otra app («servidor no disponible»): en el
                // navegador sí, y al terminar muestra el código que se pega arriba.
                HStack(spacing: 6) {
                    Text("¿Epic da error acá?").font(.caption).foregroundColor(.secondary)
                    Button("Iniciar sesión en el navegador") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.link).font(.caption)
                }
                Text("En el navegador, al terminar Epic muestra un texto con «authorizationCode»: copialo entero y pegalo arriba. Tu contraseña solo la escribís en la página de Epic.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .frame(width: 620, height: 760)
    }

    private func submit(_ code: String) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            let r = await backend.epicLogin(code)
            working = false
            if r.ok {
                dismiss()
            } else {
                error = r.error ?? "No se pudo iniciar sesión."
            }
        }
    }
}

struct EpicView: View {
    @EnvironmentObject var backend: Backend
    @AppStorage("closeOnPlay") private var closeOnPlay = true
    @State var showLogin = false
    @State var search = ""
    private let grid = [GridItem(.adaptive(minimum: 230), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Epic Games").font(.largeTitle.bold())
                    Text("Tus juegos de Epic corren en tu motor: con el programa de Epic, igual que Steam, o directo desde el launcher.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let e = backend.epic {
                    content(e)
                } else {
                    ProgressView("Cargando…").frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(28)
        }
        .sheet(isPresented: $showLogin) {
            EpicLoginSheet(url: URL(string: backend.epic?.login_url ?? "") ?? URL(string: "https://www.epicgames.com/id/login")!)
                .environmentObject(backend)
        }
        .task { await backend.refreshEpic() }
    }

    @ViewBuilder
    private func content(_ e: EpicInfo) -> some View {
        eglCard(e)
        if !e.legendary {
            setupCard(e)
        } else if e.user.isEmpty {
            loginCard(e)
        } else {
            accountRow(e)
            if !e.error.isEmpty {
                Banner(icon: "exclamationmark.triangle.fill", text: e.error)
            }
            GTACard(gta: e.gta, freeGB: e.free_gb, installJob: e.job(e.gta.app_name), setupJob: e.job("gta-setup"),
                    closeOnPlay: closeOnPlay)
        }
        FortniteCard()
        if e.legendary && !e.user.isEmpty {
            gamesGrid(e)
        }
    }

    /// El programa de Epic Games dentro del motor, igual que Steam.
    private func eglCard(_ e: EpicInfo) -> some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black)
                Image(systemName: "e.square.fill").font(.system(size: 38)).foregroundColor(.white)
            }
            .frame(width: 70, height: 70)
            VStack(alignment: .leading, spacing: 6) {
                Text("Programa de Epic Games").font(.title3.bold())
                if e.egl?.installed == true {
                    Text(e.egl?.running == true ? "Abierto en tu motor. Desde ahí tenés la tienda, tu biblioteca y las descargas, igual que Steam."
                                                : "Instalado en tu motor, igual que Steam. Los juegos que descargues ahí aparecen en tu Biblioteca.")
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Instalalo en tu motor, igual que Steam: su tienda, tu biblioteca y las descargas. La primera vez tarda unos minutos (ajusta el motor y baja el instalador de Epic).")
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let j = e.job("egl-install") {
                    if j.running {
                        JobBadge(job: j)
                    } else if j.failed, let m = j.text {
                        Text(m).font(.callout).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer()
            if e.egl?.installed == true {
                Button { backend.eglOpen() } label: {
                    Label(e.egl?.running == true ? "Mostrar Epic Games" : "Abrir Epic Games", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
            } else if e.job("egl-install")?.running != true {
                Button { backend.eglInstall() } label: {
                    Label("Instalar Epic Games", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.stroke))
    }

    private func setupCard(_ e: EpicInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preparar Epic Games").font(.title2.bold())
            Text("Se instala una sola vez un componente chico (legendary, de código abierto) que descarga y abre tus juegos de Epic sin el programa de Epic. Tarda alrededor de un minuto.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if let j = e.job("epic-setup"), j.running {
                JobBadge(job: j)
            } else {
                Button { backend.epicSetup() } label: {
                    Label("Preparar Epic Games", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                if let j = e.job("epic-setup"), j.failed, let m = j.text {
                    Text(m).foregroundColor(.orange)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func loginCard(_ e: EpicInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Conectá tu cuenta de Epic en el launcher").font(.title2.bold())
            Text("Para ver tus juegos de Epic en la Biblioteca y abrirlos sin pasar por el programa. Se abre la página oficial de Epic dentro del launcher; la sesión queda guardada.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { showLogin = true } label: {
                    Label("Iniciar sesión", systemImage: "person.crop.circle")
                }
                .buttonStyle(.borderedProminent)
                Button {
                    if let u = URL(string: e.login_url) { NSWorkspace.shared.open(u) }
                    showLogin = true
                } label: {
                    Label("Abrir en el navegador", systemImage: "safari")
                }
                .buttonStyle(.bordered)
                .help("Si el login no carga acá: inicia sesión en el navegador y pegá el código que te muestra")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func accountRow(_ e: EpicInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.fill").font(.title2).foregroundColor(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Conectado como \(e.user)").font(.headline)
                Text(e.updated > 0 ? "\(e.games.count) juegos en tu cuenta · se guardan en tu carpeta Games"
                                   : "Trayendo tus juegos de Epic…")
                    .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if let j = e.job("epic-biblioteca"), j.running {
                ProgressView().controlSize(.small)
            } else {
                Button { backend.epicRefresh() } label: { Label("Actualizar", systemImage: "arrow.clockwise") }
                    .buttonStyle(.bordered)
            }
            Button("Cerrar sesión") { Task { await backend.epicLogout() } }
                .buttonStyle(.bordered)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func gamesGrid(_ e: EpicInfo) -> some View {
        let games = e.games.filter { !$0.cloud_only && !$0.is_gta }
            .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        HStack {
            Text("Tus juegos de Epic").font(.title2.bold())
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Buscar", text: $search).textFieldStyle(.plain).frame(width: 160)
            }
            .padding(8)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        if games.isEmpty {
            Text(e.updated > 0 ? "No hay juegos de Windows para mostrar." : "Cargando tu biblioteca de Epic…")
                .foregroundColor(.secondary)
        } else {
            LazyVGrid(columns: grid, alignment: .leading, spacing: 16) {
                ForEach(games) { g in
                    EpicGameCard(game: g, closeOnPlay: closeOnPlay)
                }
            }
        }
    }
}

// MARK: - Biblioteca: juegos para descargar

struct OwnedCard: View {
    let item: OwnedItem
    @EnvironmentObject var backend: Backend
    @State var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .overlay { SteamArt(urls: item.art) }
                .overlay(alignment: .topLeading) { SourceBadge(item.source) }
                .clipped()
            VStack(alignment: .leading, spacing: 7) {
                Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1).help(item.name)
                if item.antiCheat {
                    Label("Anti-cheat: no funciona con Wine", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundColor(.yellow)
                }
                if let j = item.job, j.running {
                    JobBadge(job: j)
                } else {
                    HStack {
                        Button { download() } label: {
                            Label("Descargar", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                        if item.macNative { Chip("Mac") }
                    }
                    if let j = item.job, j.failed, let m = j.text {
                        Text(m).font(.caption2).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(hover ? kAccent.opacity(0.5) : Theme.stroke))
        .onHover { hover = $0 }
    }

    private func download() {
        if item.source == "Steam" {
            backend.install(Int(item.key) ?? 0, name: item.name)
        } else {
            backend.epicInstall(item.key, title: item.name)
        }
    }
}

struct OwnedSection: View {
    @EnvironmentObject var backend: Backend
    @State var source = "Todos"
    @State var query = ""
    @State var limit = 24
    private let grid = [GridItem(.adaptive(minimum: 200), spacing: 14, alignment: .top)]

    private var items: [OwnedItem] {
        backend.ownedItems.filter { item in
            (source == "Todos" || item.source == source)
                && (query.isEmpty || item.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        let all = items
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Para descargar").font(.title2.bold())
                Text("\(all.count)").font(.callout.weight(.semibold)).foregroundColor(.secondary)
                Spacer()
                Picker("", selection: $source) {
                    Text("Todos").tag("Todos")
                    Text("Steam").tag("Steam")
                    Text("Epic").tag("Epic")
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("Buscar", text: $query).textFieldStyle(.plain).frame(width: 140)
                }
                .padding(7)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            Text("Juegos que tenés en Steam y Epic y todavía no están en tu Mac. Los de Steam los descarga Steam; los de Epic, el launcher.")
                .font(.caption).foregroundColor(.secondary)
            SteamConnectRow()
            EpicConnectRow()
            if all.isEmpty {
                Text(query.isEmpty ? "No hay juegos para descargar." : "No encontré juegos con ese nombre.")
                    .foregroundColor(.secondary)
            } else {
                LazyVGrid(columns: grid, alignment: .leading, spacing: 14) {
                    ForEach(all.prefix(limit)) { item in
                        OwnedCard(item: item)
                    }
                }
                if all.count > limit {
                    Button("Ver más (\(all.count - limit))") { limit += 48 }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .onChange(of: source) { _ in limit = 24 }
        .onChange(of: query) { _ in limit = 24 }
    }
}

// MARK: - Tienda de Epic (ofertas y gratis de la semana)

/// Una oferta o un juego gratis de Epic.
struct EpicDeal: Identifiable, Hashable {
    let id: String
    let title: String
    let image: URL?
    let steamAppID: Int?
    let salePrice: Double?          // US$ (precio de referencia)
    let normalPrice: Double?
    let discount: Int
    let free: Bool
    let upcoming: Bool
    let until: Date?
    let url: URL?

    var art: [URL] {
        var urls: [URL] = []
        if let i = image { urls.append(i) }
        if let s = steamAppID { urls += steamArt(String(s), "header.jpg") }
        return urls
    }
}

/// Igual que norm_title() del motor: minúsculas y solo letras/números ASCII.
func normTitle(_ s: String) -> String {
    var out = ""
    var space = false
    for ch in s.lowercased().unicodeScalars {
        if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
            if space && !out.isEmpty { out.append(" ") }
            out.unicodeScalars.append(ch)
            space = false
        } else {
            space = true
        }
    }
    return out
}

struct CompatInfo: Codable {
    let steam: [String: String]
    let epic: [String: String]
    let names: [String: String]
}

enum EpicStoreAPI {
    static let freeURL = URL(string: "https://store-site-backend-static-ipv4.ak.epicgames.com/freeGamesPromotions?locale=es-ES&country=AR&allowCountries=AR")
    static let dealsURL = URL(string: "https://www.cheapshark.com/api/1.0/deals?storeID=25&onSale=1&sortBy=Deal%20Rating&pageSize=60")

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Juegos gratis esta semana (y los de la semana que viene) según el backend público de Epic.
    static func parseFree(_ data: Data) -> [EpicDeal] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let d = root["data"] as? [String: Any], let cat = d["Catalog"] as? [String: Any],
              let ss = cat["searchStore"] as? [String: Any], let els = ss["elements"] as? [[String: Any]]
        else { return [] }
        let now = Date()
        var out: [EpicDeal] = []
        for el in els {
            guard let title = el["title"] as? String else { continue }
            let promos = el["promotions"] as? [String: Any]
            func offers(_ key: String) -> [[String: Any]] {
                ((promos?[key] as? [[String: Any]]) ?? []).flatMap { ($0["promotionalOffers"] as? [[String: Any]]) ?? [] }
            }
            func isFree(_ o: [String: Any]) -> Bool {
                let ds = o["discountSetting"] as? [String: Any]
                return jsonInt(ds?["discountPercentage"]) == 0
            }
            var free = false, upcoming = false
            var until: Date?
            if let o = offers("promotionalOffers").first(where: isFree),
               let start = date(o["startDate"]), let end = date(o["endDate"]), start <= now, now < end {
                free = true
                until = end
            } else if let o = offers("upcomingPromotionalOffers").first(where: isFree), let start = date(o["startDate"]) {
                upcoming = true
                until = start
            }
            guard free || upcoming else { continue }
            var slug: String?
            for key in ["offerMappings"] {
                if let m = (el[key] as? [[String: Any]])?.first?["pageSlug"] as? String { slug = m }
            }
            if slug == nil, let ns = el["catalogNs"] as? [String: Any],
               let m = (ns["mappings"] as? [[String: Any]])?.first?["pageSlug"] as? String { slug = m }
            if slug == nil, let p = el["productSlug"] as? String, !p.isEmpty {
                slug = p.replacingOccurrences(of: "/home", with: "")
            }
            var image: URL?
            for want in ["OfferImageWide", "DieselStoreFrontWide", "Thumbnail", "OfferImageTall"] {
                if image != nil { break }
                for k in (el["keyImages"] as? [[String: Any]]) ?? [] where (k["type"] as? String) == want {
                    if let u = k["url"] as? String { image = epicImageURL(u) }
                    break
                }
            }
            let page = slug.flatMap { URL(string: "https://store.epicgames.com/es-ES/p/\($0)") }
                ?? URL(string: "https://store.epicgames.com/es-ES/free-games")
            out.append(EpicDeal(id: "free:" + ((el["id"] as? String) ?? title), title: title, image: image,
                                steamAppID: nil, salePrice: 0, normalPrice: nil, discount: 100, free: free,
                                upcoming: upcoming, until: until, url: page))
        }
        return out.sorted { ($0.free ? 0 : 1, $0.title) < ($1.free ? 0 : 1, $1.title) }
    }

    /// Ofertas de la tienda de Epic con mejor relación descuento/calidad (CheapShark, precios de EE.UU.).
    static func parseDeals(_ data: Data) -> [EpicDeal] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var out: [EpicDeal] = []
        for it in arr {
            guard let title = it["title"] as? String, let dealID = it["dealID"] as? String else { continue }
            let key = normTitle(title)
            if !seen.insert(key).inserted { continue }
            let sale = (it["salePrice"] as? String).flatMap(Double.init)
            let normal = (it["normalPrice"] as? String).flatMap(Double.init)
            let savings = (it["savings"] as? String).flatMap(Double.init) ?? 0
            let steam = (it["steamAppID"] as? String).flatMap(Int.init)
            let thumb = (it["thumb"] as? String).flatMap(URL.init(string:))
            let link = URL(string: "https://www.cheapshark.com/redirect?dealID=" +
                           (dealID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? dealID))
            out.append(EpicDeal(id: "deal:" + dealID, title: title, image: steam == nil ? thumb : nil,
                                steamAppID: steam, salePrice: sale, normalPrice: normal,
                                discount: Int(savings.rounded()), free: (sale ?? 1) == 0, upcoming: false,
                                until: nil, url: link))
        }
        return out
    }
}

struct EpicDealCard: View {
    let deal: EpicDeal
    let owned: Bool
    @State var hover = false

    private var untilText: String? {
        guard let d = deal.until else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_AR")
        f.dateFormat = "d/M"
        return deal.upcoming ? "Gratis desde el \(f.string(from: d))" : "Gratis hasta el \(f.string(from: d))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .overlay { SteamArt(urls: deal.art) }
                .overlay(alignment: .topLeading) { SourceBadge("Epic") }
                .overlay(alignment: .topTrailing) {
                    if deal.free || deal.upcoming {
                        Text(deal.upcoming ? "PRÓXIMO" : "GRATIS")
                            .font(.caption.weight(.heavy))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(kAccent, in: Capsule()).foregroundColor(.black).padding(8)
                    } else if deal.discount > 0 {
                        Text("-\(deal.discount)%")
                            .font(.caption.weight(.heavy))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.green.opacity(0.85), in: Capsule()).foregroundColor(.black).padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(deal.title).font(.headline).lineLimit(1).help(deal.title)
            HStack(spacing: 6) {
                if let u = untilText {
                    Text(u).font(.callout.weight(.semibold)).foregroundColor(kAccent)
                } else {
                    if let n = deal.normalPrice, n > (deal.salePrice ?? 0) {
                        Text(String(format: "US$ %.2f", n)).font(.caption).strikethrough().foregroundColor(.secondary)
                    }
                    if let s = deal.salePrice {
                        Text(s == 0 ? "Gratis" : String(format: "US$ %.2f", s)).font(.callout.weight(.semibold))
                    }
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            if owned {
                Label("En tu biblioteca", systemImage: "checkmark.circle.fill").font(.callout).foregroundColor(.green)
            } else {
                if deal.free {
                    Button { open() } label: {
                        Label("Conseguir en Epic", systemImage: "gift.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button { open() } label: {
                        Label(deal.upcoming ? "Todavía no" : "Ver en Epic", systemImage: "cart.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(deal.upcoming)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(hover ? kAccent.opacity(0.5) : Theme.stroke))
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
    }

    private func open() {
        if let u = deal.url { NSWorkspace.shared.open(u) }
    }
}

// MARK: - Descargas

struct DownloadsView: View {
    @EnvironmentObject var backend: Backend
    @State var steamToCancel: Game?
    @State var epicToCancel: EpicJob?

    private var active: [Game] { backend.library.games.filter { !$0.isInstalled } }
    private var epicActive: [EpicJob] {
        backend.epic?.jobs.filter { $0.kind == "install" && ($0.running || $0.failed || $0.paused) } ?? []
    }
    private var eglDownloads: [EpicGame] { backend.epic?.games.filter { $0.isDownloading } ?? [] }
    private var eglInstallJob: EpicJob? {
        guard let j = backend.epic?.job("egl-install"), j.running || j.failed else { return nil }
        return j
    }
    private var steamOpen: Bool { backend.library.steam_running }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Descargas").font(.largeTitle.bold())
                Spacer()
                if backend.eglInstalled {
                    Button { backend.eglOpen() } label: {
                        Label("Abrir Epic Games", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.bordered)
                } else if eglInstallJob?.running != true {
                    Button { backend.eglInstall() } label: {
                        Label("Instalar Epic Games", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .help("Instala el programa de Epic Games en tu motor, igual que Steam (unos minutos)")
                }
                Button { backend.openSteam() } label: {
                    Label("Abrir Steam", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.bordered)
                Button { backend.resetEngine() } label: {
                    Label("Destrabar", systemImage: "arrow.counterclockwise.circle")
                }
                .buttonStyle(.bordered)
                .help("Cierra Steam, Epic o juegos que quedaron colgados")
            }
            if active.isEmpty && epicActive.isEmpty && eglDownloads.isEmpty && eglInstallJob == nil {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle").font(.system(size: 44)).foregroundColor(.secondary)
                    Text("No hay descargas en curso").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        if let j = eglInstallJob {
                            row(art: [], title: "Programa de Epic Games", source: "Epic") {
                                if j.running {
                                    JobBadge(job: j)
                                } else {
                                    Text(j.text ?? "No se pudo instalar.").font(.caption).foregroundColor(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            } buttons: {
                                if j.failed {
                                    Button("Reintentar") { backend.eglInstall() }.buttonStyle(.bordered)
                                }
                            }
                        }
                        ForEach(epicActive, id: \.key) { j in
                            row(art: backend.epic?.games.first(where: { $0.app_name == j.key })?.art ?? [],
                                title: j.title ?? j.key, source: "Epic") {
                                if j.running {
                                    JobBadge(job: j)
                                } else if j.paused {
                                    Text(j.progress.map { String(format: "En pausa · %.0f%%", $0 * 100) } ?? "En pausa")
                                        .font(.caption).foregroundColor(.secondary)
                                } else {
                                    Text(j.text ?? "Se interrumpió.").font(.caption).foregroundColor(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            } buttons: {
                                if j.running {
                                    Button { backend.epicPause(j.key, title: j.title ?? j.key) } label: {
                                        Label("Pausar", systemImage: "pause.fill")
                                    }
                                    .buttonStyle(.bordered)
                                } else {
                                    Button { backend.epicInstall(j.key, title: j.title ?? j.key) } label: {
                                        Label(j.paused ? "Reanudar" : "Reintentar", systemImage: "play.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                                Button(role: .destructive) { epicToCancel = j } label: {
                                    Label("Cancelar", systemImage: "xmark")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        ForEach(eglDownloads) { g in
                            row(art: g.art, title: g.title, source: "Epic") {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Descargando en el programa de Epic").font(.caption).foregroundColor(.secondary)
                                }
                            } buttons: {
                                Button("Pausar o cancelar en Epic") { backend.eglOpen() }
                                    .buttonStyle(.bordered)
                                    .help("Esta descarga la hace el programa de Epic: se maneja desde su ventana de Descargas")
                            }
                        }
                        ForEach(active) { g in
                            let paused = g.state == "paused" || !steamOpen
                            row(art: steamArt(g.appid, "header.jpg"), title: g.displayName, source: "Steam") {
                                if paused {
                                    Text(g.progress.map { String(format: "En pausa · %.0f%%", $0 * 100) } ?? "En pausa")
                                        .font(.caption).foregroundColor(.secondary)
                                    if !steamOpen {
                                        Text("Steam está cerrado: tocá Reanudar para seguir.")
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                } else {
                                    DownloadBadge(game: g)
                                }
                            } buttons: {
                                if paused {
                                    Button { backend.openSteam() } label: {
                                        Label("Reanudar", systemImage: "play.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                } else {
                                    Button { backend.steamPause() } label: {
                                        Label("Pausar", systemImage: "pause.fill")
                                    }
                                    .buttonStyle(.bordered)
                                    .help("Steam no deja pausar un solo juego desde afuera: se cierra Steam y se pausan sus descargas")
                                }
                                Button(role: .destructive) { steamToCancel = g } label: {
                                    Label("Cancelar", systemImage: "xmark")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
            Text("Steam descarga sus juegos y el launcher los de Epic; el progreso se actualiza solo cada pocos segundos. Si cerrás el launcher, las descargas de Epic siguen.")
                .font(.caption).foregroundColor(.secondary)
        }
        .padding(28)
        .confirmationDialog("¿Cancelar la descarga?", isPresented: Binding(
            get: { steamToCancel != nil }, set: { if !$0 { steamToCancel = nil } }), presenting: steamToCancel) { g in
            Button("Cancelar y borrar \(g.displayName)", role: .destructive) { backend.steamCancel(g) }
        } message: { g in
            Text("Se borra lo que se descargó de \(g.displayName). Steam te va a pedir confirmarlo.")
        }
        .confirmationDialog("¿Cancelar la descarga?", isPresented: Binding(
            get: { epicToCancel != nil }, set: { if !$0 { epicToCancel = nil } }), presenting: epicToCancel) { j in
            Button("Cancelar y borrar \(j.title ?? j.key)", role: .destructive) {
                backend.epicCancel(j.key, title: j.title ?? j.key)
            }
        } message: { j in
            Text("Se borra lo que se descargó de \(j.title ?? j.key). Si después lo querés, se descarga de cero.")
        }
    }

    private func row<Info: View, Buttons: View>(art: [URL], title: String, source: String,
                                                @ViewBuilder info: () -> Info,
                                                @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 14) {
            SteamArt(urls: art)
                .frame(width: 150, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(source).font(.caption2.weight(.heavy)).foregroundColor(.secondary)
                }
                info()
            }
            Spacer()
            HStack(spacing: 8) {
                buttons()
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Epic en Biblioteca y Ajustes

/// Sin sesión de Steam no se muestran juegos de Steam para descargar: se avisa y se ofrece abrir Steam.
struct SteamConnectRow: View {
    @EnvironmentObject var backend: Backend

    var body: some View {
        if backend.library.errors.isEmpty && backend.library.steam_logged == false {
            HStack(spacing: 12) {
                Image(systemName: "gamecontroller.fill").font(.title2)
                Text("Iniciá sesión en Steam para ver también tus juegos de Steam.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Abrir Steam") { backend.openSteam() }.buttonStyle(.borderedProminent)
            }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

struct EpicConnectRow: View {
    @EnvironmentObject var backend: Backend
    @State var showLogin = false

    var body: some View {
        Group {
            if let e = backend.epic, !e.legendary {
                row("Para ver también tus juegos de Epic, prepará su componente (una sola vez, alrededor de 1 minuto).") {
                    if let j = e.job("epic-setup"), j.running {
                        JobBadge(job: j)
                    } else {
                        Button("Preparar Epic") { backend.epicSetup() }.buttonStyle(.borderedProminent)
                    }
                }
            } else if let e = backend.epic, e.user.isEmpty {
                row("Conectá tu cuenta de Epic para ver también tus juegos de Epic.") {
                    Button("Conectar Epic") { showLogin = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .sheet(isPresented: $showLogin) {
            EpicLoginSheet(url: URL(string: backend.epic?.login_url ?? "") ?? URL(string: "https://www.epicgames.com/id/login")!)
                .environmentObject(backend)
        }
    }

    private func row<Trailing: View>(_ text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "e.square.fill").font(.title2)
            Text(text).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            trailing()
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Una fila de cuenta en Ajustes: estado a la izquierda y el botón del paso que sigue a la derecha.
struct AccountRow<Actions: View>: View {
    let icon: String
    var tint: Color = .secondary
    let title: String
    var detail: String? = nil
    var warning: String? = nil
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundColor(tint).frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let warning {
                    Text(warning).font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { actions() }
        }
        .padding(.vertical, 3)
    }
}

/// Steam: instalar → iniciar sesión → conectado.
struct SteamAccountSettings: View {
    @EnvironmentObject var backend: Backend
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var s: SetupInfo? { backend.setup }
    private var job: EpicJob? { s?.job("setup-steam") }

    var body: some View {
        Group {
            if s == nil {
                AccountRow(icon: "hourglass", title: "Revisando Steam…") { ProgressView().controlSize(.small) }
            } else if let j = job, j.running {
                AccountRow(icon: "arrow.down.circle", tint: kAccent, title: "Instalando Steam…",
                           detail: j.text ?? "La primera vez se actualiza solo: puede tardar unos minutos.") {
                    ProgressView().controlSize(.small)
                }
            } else if s?.engine != true {
                AccountRow(icon: "exclamationmark.circle", tint: .orange, title: "Falta el motor de juegos",
                           detail: "Steam se instala adentro del motor. Instalalo primero desde la pantalla de bienvenida.") {
                    EmptyView()
                }
            } else if s?.steam != true {
                AccountRow(icon: "arrow.down.circle", title: "Steam no está instalado",
                           detail: "Se instala la versión de Windows dentro de tu motor. Cuando termina, se abre para que inicies sesión.",
                           warning: job?.failed == true ? job?.text : nil) {
                    Button("Instalar Steam") { backend.setupSteam() }.buttonStyle(.borderedProminent)
                }
            } else if s?.steam_logged != true {
                AccountRow(icon: "person.crop.circle.badge.questionmark", tint: kAccent,
                           title: "Steam listo · falta iniciar sesión",
                           detail: "Se abre la ventana de Steam: entrá con tu usuario y contraseña o con el código QR de la app de Steam.") {
                    Button("Iniciar sesión") { backend.openSteam() }.buttonStyle(.borderedProminent)
                }
            } else {
                AccountRow(icon: "checkmark.circle.fill", tint: .green,
                           title: (s?.steam_user ?? "").isEmpty ? "Sesión iniciada en Steam" : "Conectado como \(s?.steam_user ?? "")",
                           detail: "Tus juegos de Steam aparecen en la Biblioteca. Para cambiar de cuenta: abrí Steam › Steam › Cambiar de cuenta.") {
                    Button("Abrir Steam") { backend.openSteam() }
                }
            }
        }
        .task { await backend.refreshSetup() }
        .onReceive(timer) { _ in
            // Mientras falte algo, se vuelve a mirar: así aparece «Conectado» apenas entrás en Steam.
            if s?.steam_logged != true { Task { await backend.refreshSetup() } }
        }
    }
}

/// Epic Games: instalar → iniciar sesión → conectado; y aparte, el programa de Epic (opcional).
struct EpicAccountSettings: View {
    @EnvironmentObject var backend: Backend
    @State var showLogin = false
    @State var waitingSetup = false
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var e: EpicInfo? { backend.epic }

    var body: some View {
        Group {
            if let e {
                account(e)
                program(e)
            } else {
                AccountRow(icon: "hourglass", title: "Revisando Epic Games…") { ProgressView().controlSize(.small) }
            }
        }
        .task { await backend.refreshEpic() }
        .onReceive(timer) { _ in
            let busy = e?.job("epic-setup")?.running == true || e?.job("egl-install")?.running == true
            if busy || waitingSetup { Task { await backend.refreshEpic() } }
        }
        .onChange(of: e?.legendary ?? false) { ready in
            // Recién instalado desde acá: se abre solo el inicio de sesión.
            if ready && waitingSetup && (e?.user ?? "").isEmpty { showLogin = true }
            if ready { waitingSetup = false }
        }
        .sheet(isPresented: $showLogin) {
            EpicLoginSheet(url: URL(string: backend.epic?.login_url ?? "") ?? URL(string: "https://www.epicgames.com/id/login")!)
                .environmentObject(backend)
        }
    }

    @ViewBuilder
    private func account(_ e: EpicInfo) -> some View {
        let job = e.job("epic-setup")
        if !e.user.isEmpty {
            AccountRow(icon: "checkmark.circle.fill", tint: .green, title: "Conectado como \(e.user)",
                       detail: "Tus juegos de Epic aparecen en la Biblioteca y en la sección Epic Games.") {
                Button("Actualizar juegos") { backend.epicRefresh() }
                Button("Cerrar sesión") { Task { await backend.epicLogout() } }
            }
        } else if e.legendary {
            AccountRow(icon: "person.crop.circle.badge.questionmark", tint: kAccent,
                       title: "Epic Games listo · falta iniciar sesión",
                       detail: "Se abre la página de Epic dentro del launcher: entrás con tu cuenta y listo.") {
                Button("Iniciar sesión") { showLogin = true }.buttonStyle(.borderedProminent)
            }
        } else if let j = job, j.running {
            AccountRow(icon: "arrow.down.circle", tint: kAccent, title: "Instalando Epic Games…",
                       detail: "Alrededor de un minuto. Después se abre el inicio de sesión.") {
                ProgressView().controlSize(.small)
            }
        } else {
            AccountRow(icon: "arrow.down.circle", title: "Epic Games no está instalado",
                       detail: "Se instala lo que usa Neo Launcher para ver, bajar y abrir tus juegos de Epic. Cuando termina, se abre el inicio de sesión.",
                       warning: job?.failed == true ? job?.text : nil) {
                Button("Instalar Epic Games") {
                    waitingSetup = true
                    backend.epicSetup()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func program(_ e: EpicInfo) -> some View {
        let job = e.job("egl-install")
        AccountRow(icon: "macwindow", tint: backend.eglInstalled ? .green : .secondary,
                   title: backend.eglInstalled ? "Programa de Epic Games instalado" : "Programa de Epic Games (opcional)",
                   detail: "El mismo de Windows, como Steam, con su propio inicio de sesión. Solo hace falta para juegos que piden abrirse desde Epic.",
                   warning: job?.failed == true ? job?.text : nil) {
            if backend.eglInstalled {
                Button("Abrir e iniciar sesión") { backend.eglOpen() }
            } else if job?.running == true {
                ProgressView().controlSize(.small)
            } else {
                Button("Instalar") { backend.eglInstall() }
            }
        }
    }
}

// MARK: - Rendimiento

struct StatTile: View {
    let title: String
    let value: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).font(.title3).foregroundColor(color)
            Text(value).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.caption).foregroundColor(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct PerformanceView: View {
    @EnvironmentObject var backend: Backend

    private func levelIcon(_ level: String) -> String {
        switch level {
        case "ok": return "checkmark.circle.fill"
        case "warn": return "exclamationmark.triangle.fill"
        case "bad": return "xmark.octagon.fill"
        default: return "info.circle"
        }
    }

    private func levelColor(_ level: String) -> Color {
        switch level {
        case "ok": return .green
        case "warn": return .orange
        case "bad": return .red
        default: return .secondary
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Rendimiento").font(.largeTitle.bold())
                    Spacer()
                    Button { backend.resetEngine() } label: {
                        Label("Destrabar motor", systemImage: "arrow.counterclockwise.circle")
                    }
                    .buttonStyle(.bordered)
                    .help("Si Steam, Epic o un juego quedaron colgados: los cierra para que puedas abrirlos de nuevo")
                }
                if let s = backend.status {
                    HStack(spacing: 14) {
                        StatTile(title: "Presión de memoria", value: pressureText(s.pressure),
                                 color: pressureColor(s.pressure), icon: "memorychip")
                        StatTile(title: "Swap en uso",
                                 value: s.swap_mb.map { String(format: "%.1f GB", $0 / 1024) } ?? "—",
                                 color: (s.swap_mb ?? 0) > 1024 ? .orange : .green, icon: "internaldrive")
                        StatTile(title: "Energía",
                                 value: s.low_power ? "Bajo consumo" : (s.on_battery ? "Batería" : "Cargador"),
                                 color: (s.low_power || s.on_battery) ? .orange : .green, icon: "bolt.fill")
                        StatTile(title: "Motor", value: s.d3dmetal.isEmpty ? s.engine : "D3DMetal \(s.d3dmetal)",
                                 color: kAccent, icon: "cpu")
                    }
                }
                GroupBox {
                    if let sess = backend.lastSession {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Última partida: \(sess.game ?? "CS2") · \(sess.when)").font(.headline)
                            ForEach(sess.items, id: \.self) { it in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: levelIcon(it.level)).foregroundColor(levelColor(it.level))
                                    Text(it.message).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    } else {
                        Text("Jugá una partida y acá vas a ver el diagnóstico: memoria, swap, qué apps compitieron con el juego y si hubo calor.")
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }
                } label: {
                    Label("Diagnóstico", systemImage: "stethoscope")
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Abrí Discord antes de jugar y dejalo minimizado (⌘M).", systemImage: "bubble.left.fill")
                        Label("En Discord: aceleración por hardware desactivada y supresión de ruido Estándar.", systemImage: "waveform")
                        Label("Si los FPS caen tras 15–20 min es calor: bajá fps_max o subí FSR en Ajustes.", systemImage: "thermometer")
                        Label("Jugá enchufado y sobre una superficie dura.", systemImage: "powerplug.fill")
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                } label: {
                    Label("Consejos para la MacBook Neo", systemImage: "lightbulb")
                }
            }
            .padding(28)
        }
    }
}

// MARK: - Ajustes

struct SettingsView: View {
    @EnvironmentObject var backend: Backend
    @AppStorage("closeOnPlay") private var closeOnPlay = true

    var body: some View {
        Form {
            Section("Launcher") {
                Toggle("Cerrar el launcher al empezar a jugar (no ocupa memoria en partida)", isOn: $closeOnPlay)
            }
            Section("Steam") {
                SteamAccountSettings()
            }
            Section("Epic Games") {
                EpicAccountSettings()
            }
            Section("Motor y juego") {
                ForEach(backend.settings) { item in
                    SettingRow(item: item)
                }
            }
            Section("Compartir Neo Launcher") {
                ShareSettings()
            }
            Section("Apoyar Neo Launcher") {
                DonateSettings()
            }
            Section("Ayuda") {
                HelpSettings()
                Text("Cada juego tiene sus propios ajustes (MetalFX, FPS, sincronización, opciones de inicio): en la Biblioteca, tocá ⋯ en el juego › Ajustes del juego.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct SettingRow: View {
    let item: SettingItem
    @EnvironmentObject var backend: Backend
    @State var text = ""

    var body: some View {
        switch item.kind {
        case "bool":
            Toggle(item.label, isOn: Binding(
                get: { item.value == "true" },
                set: { v in Task { await backend.set(item.key, v ? "true" : "false") } }))
        case "choice":
            Picker(item.label, selection: Binding(
                get: { item.value },
                set: { v in Task { await backend.set(item.key, v) } })) {
                ForEach(item.choices ?? [], id: \.self) { c in
                    Text(c).tag(c)
                }
            }
        case "int":
            Stepper(value: Binding(
                get: { Int(item.value) ?? 0 },
                set: { v in Task { await backend.set(item.key, String(v)) } }),
                    in: 0...1000, step: item.key.hasPrefix("fps") ? 10 : 5) {
                HStack {
                    Text(item.label)
                    Spacer()
                    Text(item.value).monospacedDigit().foregroundColor(.secondary)
                }
            }
        default:
            LabeledContent(item.label) {
                TextField("", text: $text)
                    .frame(width: 150)
                    .multilineTextAlignment(.trailing)
                    .onSubmit { Task { await backend.set(item.key, text) } }
                    .onAppear { text = item.value }
            }
        }
    }
}

// MARK: - Ajustes por juego, cómo anduvo y ayuda

struct CompatBadge: Codable, Hashable {
    let level: String
    let text: String
    let custom: Bool?

    var color: Color {
        switch level {
        case "perfecto", "funciona": return .green
        case "problemas": return .yellow
        case "falla": return .orange
        case "bloqueado": return .red
        default: return .secondary
        }
    }
    var icon: String {
        switch level {
        case "perfecto": return "checkmark.seal.fill"
        case "funciona": return "checkmark.circle.fill"
        case "problemas": return "exclamationmark.circle.fill"
        case "falla": return "exclamationmark.triangle.fill"
        case "bloqueado": return "xmark.octagon.fill"
        default: return "questionmark.circle"
        }
    }
    var short: String {
        switch level {
        case "perfecto": return "Perfecto"
        case "funciona": return "Funciona"
        case "problemas": return "Con problemas"
        case "falla": return "Se cerró"
        case "bloqueado": return "No funciona"
        default: return "Sin probar"
        }
    }
}

struct CompatPill: View {
    let badge: CompatBadge

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: badge.icon)
            Text(badge.short)
            if badge.custom == true {
                Image(systemName: "slider.horizontal.3").help("Tiene ajustes propios")
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundColor(badge.color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(badge.color.opacity(0.14), in: Capsule())
        .help(badge.text)
    }
}

struct PendingReport: Codable, Hashable, Identifiable {
    let key: String
    let title: String
    let outcome: String
    let seconds: Int
    let when: String
    var id: String { key + when }
    var failed: Bool { outcome == "crash" || outcome == "no_start" }
}

struct GameRef: Identifiable, Hashable {
    let key: String      // steam:730 · epic:Sugar
    let title: String
    var id: String { key }
}

struct GameSettingItem: Codable, Identifiable, Hashable {
    let key: String
    let label: String
    let kind: String
    let help: String
    let choices: [String]?
    let choice_labels: [String]?
    let value: String
    let custom: Bool
    var id: String { key }
}

struct GameSettingsInfo: Codable {
    let key: String
    let items: [GameSettingItem]
    let metalfx_ready: Bool
    let note: String
}

struct ActionResult: Codable {
    let ok: Bool
    let errors: [String]?
    let path: String?
    let error: String?
}

/// Menú de cada juego: ajustes, acceso directo y cómo anduvo.
struct GameExtraMenu: View {
    let ref: GameRef
    let backend: Backend

    var body: some View {
        Button("Ajustes del juego…") { backend.settingsFor = ref }
        Button("Crear acceso directo en el Escritorio") { backend.makeShortcut(ref) }
        Menu("Contar cómo anduvo") {
            Button("Perfecto") { backend.report(ref, "perfecto") }
            Button("Con problemas") { backend.report(ref, "problemas") }
            Button("No anda") { backend.report(ref, "no") }
            Divider()
            Button("Olvidar lo que pasó") { backend.report(ref, "borrar") }
        }
    }
}

struct GameSettingsSheet: View {
    let ref: GameRef
    @EnvironmentObject var backend: Backend
    @Environment(\.dismiss) private var dismiss
    @State private var info: GameSettingsInfo?
    @State private var texts: [String: String] = [:]
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ajustes de \(ref.title)").font(.title2.bold())
                    Text("Solo cambian este juego. Lo que no toques sigue el ajuste general.")
                        .font(.callout).foregroundColor(.secondary)
                }
                Spacer()
            }
            if let info {
                Form {
                    ForEach(info.items) { item in
                        row(item, info: info)
                    }
                }
                .formStyle(.grouped)
                if !info.note.isEmpty {
                    Label(info.note, systemImage: "info.circle").font(.caption).foregroundColor(.secondary)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
            if let error {
                Text(error).font(.callout).foregroundColor(.orange)
            }
            HStack {
                Button("Volver a los ajustes generales") {
                    Task { await apply(["__reset__"]) }
                }
                Spacer()
                Button("Listo") { saveTextsAndClose() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 560, height: 600)
        .task { await load() }
    }

    @ViewBuilder
    private func row(_ item: GameSettingItem, info: GameSettingsInfo) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            switch item.kind {
            case "bool":
                Toggle(isOn: Binding(
                    get: { item.value == "true" },
                    set: { v in Task { await apply(["\(item.key)=\(v ? "true" : "false")"]) } })) {
                    itemLabel(item)
                }
                .disabled(item.key == "metalfx" && !info.metalfx_ready)
            case "choice":
                Picker(selection: Binding(
                    get: { item.value },
                    set: { v in Task { await apply(["\(item.key)=\(v)"]) } })) {
                    ForEach(Array((item.choices ?? []).enumerated()), id: \.offset) { i, c in
                        Text(item.choice_labels?[safe: i] ?? c).tag(c)
                    }
                } label: {
                    itemLabel(item)
                }
            default:
                VStack(alignment: .leading, spacing: 4) {
                    itemLabel(item)
                    TextField(item.key == "args" ? "-windowed" : "CLAVE=valor",
                              text: Binding(get: { texts[item.key] ?? item.value },
                                            set: { texts[item.key] = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { Task { await apply(["\(item.key)=\(texts[item.key] ?? "")"]) } }
                }
            }
            Text(item.key == "metalfx" && !info.metalfx_ready
                 ? "Tu motor no tiene el puente de MetalFX instalado." : item.help)
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func itemLabel(_ item: GameSettingItem) -> some View {
        HStack(spacing: 6) {
            Text(item.label)
            if item.custom {
                Text("propio").font(.caption2.weight(.semibold)).foregroundColor(kAccent)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(kAccent.opacity(0.15), in: Capsule())
            }
        }
    }

    private func load() async {
        let data = await Backend.python(["--game-settings", ref.key])
        if let v = try? JSONDecoder().decode(GameSettingsInfo.self, from: data) {
            info = v
            texts = [:]
        } else {
            error = "No pude leer los ajustes del juego."
        }
    }

    private func apply(_ assignments: [String]) async {
        let r = await backend.gameSet(ref, assignments)
        error = r
        await load()
    }

    private func saveTextsAndClose() {
        let pending = (info?.items ?? []).filter { $0.kind == "text" }.compactMap { item -> String? in
            guard let t = texts[item.key], t != item.value else { return nil }
            return "\(item.key)=\(t)"
        }
        Task {
            if !pending.isEmpty {
                let r = await backend.gameSet(ref, pending)
                if let r {
                    error = r
                    await load()
                    return
                }
            }
            dismiss()
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

struct ReportSheet: View {
    let pending: PendingReport
    @EnvironmentObject var backend: Backend
    @Environment(\.dismiss) private var dismiss

    private var ref: GameRef { GameRef(key: pending.key, title: pending.title) }
    private var headline: String {
        switch pending.outcome {
        case "crash": return "\(pending.title) se cerró al abrir"
        case "no_start": return "\(pending.title) no llegó a abrir"
        case "crash_late": return "\(pending.title) se cayó mientras jugabas"
        default: return "¿Cómo anduvo \(pending.title)?"
        }
    }
    private var detail: String {
        switch pending.outcome {
        case "crash", "no_start":
            return "Podés probar con otros ajustes (por ejemplo, otra sincronización). Si se cierra dos veces seguidas, lo paso a «No funcionan con tu motor»."
        case "crash_late":
            return "Jugaste \(minutes). Contame cómo anduvo hasta ahí: así sé qué juegos andan bien."
        default:
            return "Jugaste \(minutes). Tu respuesta queda en la insignia del juego y ayuda a saber qué anda con tu motor."
        }
    }
    private var minutes: String {
        let m = max(1, pending.seconds / 60)
        return m < 60 ? "\(m) min" : String(format: "%d h %02d min", m / 60, m % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: pending.failed ? "exclamationmark.triangle.fill" : "gamecontroller.fill")
                    .font(.system(size: 30))
                    .foregroundColor(pending.failed ? .orange : kAccent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline).font(.title3.bold())
                    Text(detail).font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if pending.failed {
                HStack {
                    Button("Probar otros ajustes") {
                        backend.answer(pending, "descartar")
                        dismiss()
                        let target = ref
                        let b = backend
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            b.settingsFor = target
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("No anda con mi Mac") { backend.answer(pending, "no"); dismiss() }
                    Spacer()
                    Button("Ahora no") { backend.answer(pending, "descartar"); dismiss() }
                }
            } else {
                HStack {
                    Button("Perfecto") { backend.answer(pending, "perfecto"); dismiss() }
                        .buttonStyle(.borderedProminent)
                    Button("Con problemas") { backend.answer(pending, "problemas"); dismiss() }
                    Button("No anduvo") { backend.answer(pending, "no"); dismiss() }
                    Spacer()
                    Button("Ahora no") { backend.answer(pending, "descartar"); dismiss() }
                }
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

struct HelpSettings: View {
    @EnvironmentObject var backend: Backend
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Informe de problema")
                    Text("Guarda en el Escritorio un .zip con los registros del motor, de Steam y de tus juegos, para mandarlo si necesitás ayuda. No incluye contraseñas ni la sesión de Epic.")
                        .font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(busy ? "Creando…" : "Crear informe") {
                    busy = true
                    Task {
                        await backend.supportBundle()
                        busy = false
                    }
                }
                .disabled(busy)
            }
        }
    }
}

struct DonateSettings: View {
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Invitame un cafecito")
                Text("Neo Launcher es gratis y va a seguir así. Si te sirve, una donación ayuda a probar más juegos y a firmar la app con Apple para que abra sin el paso de «Abrir igual». Donar no desbloquea nada: todas las funciones son para todos.")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Button {
                    NSWorkspace.shared.open(kDonateURL)
                } label: {
                    Label("Donar", systemImage: "heart.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(kDonatePink)
                .help("Abre Cafecito en el navegador")
                Button("Página web") { NSWorkspace.shared.open(kWebsiteURL) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }
}

// MARK: - Assetto Corsa: carrera armada por Neo Launcher (su menú .NET no anda con Wine)

let kACAppID = "244210"

struct ACCar: Codable, Hashable {
    let id: String
    let name: String
    let brand: String
    let cls: String
    let skins: [String]
}

struct ACTrack: Codable, Hashable {
    let id: String
    let layout: String
    let name: String
    let length: Int
    let pits: Int
    var uid: String { id + "/" + layout }
}

struct ACMode: Codable, Hashable {
    let id: String
    let name: String
}

struct ACOptions: Codable, Hashable {
    var car: String
    var skin: String
    var track: String
    var layout: String
    var mode: String
    var opponents: Int
    var laps: Int
    var ai_level: Int
    var assists: String
    var auto_shift: Bool
    var time: String
}

struct ACInfo: Codable {
    let installed: Bool
    let cars: [ACCar]
    let tracks: [ACTrack]
    let last: ACOptions
    let modes: [ACMode]
}

struct ACSheet: View {
    @EnvironmentObject var backend: Backend
    @Environment(\.dismiss) private var dismiss
    @State private var info: ACInfo?
    @State private var o: ACOptions?
    @State private var carSearch = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "flag.checkered").font(.system(size: 28)).foregroundColor(kAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Assetto Corsa").font(.title2.bold())
                    Text("Elegí auto, pista y modo: Neo Launcher arma la carrera y abre la simulación directo (el menú original del juego no anda en Mac).")
                        .font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let info, let opts = o {
                Form {
                    Section("Auto") {
                        TextField("Buscar auto (marca o modelo)", text: $carSearch)
                            .textFieldStyle(.roundedBorder)
                        Picker("Auto", selection: Binding(get: { o?.car ?? "" }, set: { v in
                            o?.car = v
                            o?.skin = info.cars.first(where: { $0.id == v })?.skins.first ?? ""
                        })) {
                            ForEach(filteredCars(info), id: \.id) { c in
                                Text(c.brand.isEmpty ? c.name : "\(c.name)").tag(c.id)
                            }
                        }
                        let skins = info.cars.first(where: { $0.id == opts.car })?.skins ?? []
                        if skins.count > 1 {
                            Picker("Pintura", selection: bind(\.skin, "")) {
                                ForEach(skins, id: \.self) { s in
                                    Text(prettySkin(s)).tag(s)
                                }
                            }
                        }
                    }
                    Section("Pista y modo") {
                        Picker("Pista", selection: Binding(get: { (o?.track ?? "") + "/" + (o?.layout ?? "") }, set: { v in
                            if let t = info.tracks.first(where: { $0.uid == v }) {
                                o?.track = t.id
                                o?.layout = t.layout
                                o?.opponents = max(1, min(o?.opponents ?? 5, max(1, min(t.pits - 1, 15))))
                            }
                        })) {
                            ForEach(info.tracks, id: \.uid) { t in
                                Text(t.length > 0 ? "\(t.name) · \(String(format: "%.1f", Double(t.length) / 1000)) km" : t.name)
                                    .tag(t.uid)
                            }
                        }
                        Picker("Modo", selection: Binding(get: { o?.mode ?? "practica" }, set: { v in
                            o?.mode = v
                            if v == "carrera" && (o?.opponents ?? 0) < 1 { o?.opponents = 5 }
                        })) {
                            ForEach(info.modes, id: \.id) { m in Text(m.name).tag(m.id) }
                        }
                        .pickerStyle(.segmented)
                        if opts.mode == "carrera" {
                            let maxRivals = max(1, min((info.tracks.first(where: { $0.uid == opts.track + "/" + opts.layout })?.pits ?? 12) - 1, 15))
                            Stepper("Rivales: \(opts.opponents)", value: bind(\.opponents, 5), in: 1...maxRivals)
                            Stepper("Vueltas: \(opts.laps)", value: bind(\.laps, 5), in: 1...50)
                            Picker("Nivel de los rivales", selection: bind(\.ai_level, 90)) {
                                Text("Fácil").tag(80)
                                Text("Medio").tag(90)
                                Text("Difícil").tag(97)
                                Text("Extremo").tag(100)
                            }
                        }
                    }
                    Section("Manejo") {
                        Picker("Ayudas", selection: bind(\.assists, "todas")) {
                            Text("Todas (ABS, control de tracción, línea ideal)").tag("todas")
                            Text("Algunas").tag("algunas")
                            Text("Ninguna").tag("ninguna")
                        }
                        Toggle("Caja automática", isOn: bind(\.auto_shift, true))
                        Picker("Hora", selection: bind(\.time, "mediodia")) {
                            Text("Mañana").tag("manana")
                            Text("Mediodía").tag("mediodia")
                            Text("Tarde").tag("tarde")
                        }
                        Text("Teclado: flechas para acelerar, frenar y doblar. También anda con joystick de Xbox o PlayStation.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                .formStyle(.grouped)
            } else if failed {
                Text("No encontré Assetto Corsa instalado en tu Steam.").foregroundColor(.orange)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ProgressView("Leyendo autos y pistas…").frame(maxWidth: .infinity, minHeight: 300)
            }
            HStack {
                Button("Cancelar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    if let opts = o {
                        backend.acPlay(opts)
                        dismiss()
                    }
                } label: {
                    Label("Correr", systemImage: "play.fill").padding(.horizontal, 10)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(o == nil)
            }
        }
        .padding(22)
        .frame(width: 600, height: 680)
        .task { await load() }
    }

    private func bind<T>(_ kp: WritableKeyPath<ACOptions, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { o?[keyPath: kp] ?? fallback }, set: { v in o?[keyPath: kp] = v })
    }

    private func filteredCars(_ info: ACInfo) -> [ACCar] {
        let q = carSearch.trimmingCharacters(in: .whitespaces).lowercased()
        var list = q.isEmpty ? info.cars : info.cars.filter {
            $0.name.lowercased().contains(q) || $0.brand.lowercased().contains(q)
        }
        // El elegido siempre tiene que estar en la lista (si no, el Picker queda vacío).
        if let cur = o?.car, !list.contains(where: { $0.id == cur }), let c = info.cars.first(where: { $0.id == cur }) {
            list.insert(c, at: 0)
        }
        return list
    }

    private func prettySkin(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "_", with: " ")
        let trimmed = t.drop(while: { $0.isNumber || $0 == " " })
        return trimmed.isEmpty ? t : String(trimmed).capitalized
    }

    private func load() async {
        let data = await Backend.python(["--json", "ac"])
        guard let v = try? JSONDecoder().decode(ACInfo.self, from: data), v.installed, !v.cars.isEmpty else {
            failed = true
            return
        }
        info = v
        o = v.last
    }
}

// MARK: - Para todos: asistente de primer inicio y paquete para compartir

/// Python que trae Neo Launcher para Macs sin las herramientas de desarrollo de Apple.
let kPortablePython = kHome.appendingPathComponent("NeoEngine/python/bin/python3").path

/// ¿Hay un Python que se pueda usar sin que macOS ofrezca instalar herramientas?
/// /usr/bin/python3 es solo un atajo: anda si están las herramientas de desarrollo (Xcode o CLT).
func pythonAvailable() -> Bool {
    if FileManager.default.isExecutableFile(atPath: kPortablePython) { return true }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
    p.arguments = ["-p"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    p.waitUntilExit()
    return p.terminationStatus == 0 && !out.isEmpty && FileManager.default.fileExists(atPath: out)
}

/// La app que se reparte trae el motor y sus scripts adentro (Contents/Resources/motor).
let kBundledMotorDir = Bundle.main.resourceURL?.appendingPathComponent("motor")
var kBundledMotorArchive: URL? {
    guard let d = kBundledMotorDir else { return nil }
    let u = d.appendingPathComponent("NeoEngine-motor.tar.xz")
    return FileManager.default.fileExists(atPath: u.path) ? u : nil
}

private func scriptVersion(_ path: String) -> [Int] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let r = text.range(of: #"VERSION = "([0-9.]+)""#, options: .regularExpression) else { return [] }
    let line = String(text[r])
    let v = line.replacingOccurrences(of: "VERSION = ", with: "").replacingOccurrences(of: "\"", with: "")
    return v.split(separator: ".").compactMap { Int($0) }
}

func versionGreater(_ a: [Int], _ b: [Int]) -> Bool {
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

/// Copia a ~/NeoEngine los scripts del motor que trae la app, si son más nuevos que los instalados.
func syncBundledEngineScripts() {
    guard let d = kBundledMotorDir else { return }
    let fm = FileManager.default
    let src = d.appendingPathComponent("cs2_launcher.py").path
    guard fm.fileExists(atPath: src) else { return }
    let root = kHome.appendingPathComponent("NeoEngine")
    try? fm.createDirectory(at: root.appendingPathComponent("logs"), withIntermediateDirectories: true)
    let dst = root.appendingPathComponent("cs2_launcher.py").path
    let newer = !fm.fileExists(atPath: dst) || versionGreater(scriptVersion(src), scriptVersion(dst))
    for name in ["cs2_launcher.py", "neo_engine.sh"] {
        let s = d.appendingPathComponent(name)
        let t = root.appendingPathComponent(name)
        guard fm.fileExists(atPath: s.path), newer || !fm.fileExists(atPath: t.path) else { continue }
        try? fm.removeItem(at: t)
        try? fm.copyItem(at: s, to: t)
    }
}

struct SetupInfo: Codable {
    let engine: Bool
    let engine_name: String
    let d3dmetal: String
    let bottle: Bool
    let steam: Bool
    let steam_logged: Bool
    let steam_user: String?
    let free_gb: Double
    let has_source: Bool
    let gptk_page: String
    let ready: Bool
    let jobs: [EpicJob]

    func job(_ key: String) -> EpicJob? { jobs.first { $0.key == key } }
}

struct GitHubAsset: Codable {
    let name: String
    let browser_download_url: String
}

struct GitHubRelease: Codable {
    let tag_name: String
    let assets: [GitHubAsset]
}

enum PythonInstaller {
    static let releaseAPI = URL(string: "https://api.github.com/repos/astral-sh/python-build-standalone/releases/latest")!

    /// Baja el Python portátil (python-build-standalone, ~20 MB) y lo deja en ~/NeoEngine/python.
    static func install(progress: @escaping @Sendable (String) -> Void) async throws {
        progress("Buscando la versión de Python para tu Mac…")
        var req = URLRequest(url: releaseAPI)
        req.setValue("NeoLauncher", forHTTPHeaderField: "User-Agent")
        let (meta, _) = try await URLSession.shared.data(for: req)
        let rel = try JSONDecoder().decode(GitHubRelease.self, from: meta)
        let wanted = [#"^cpython-3\.12\.\d+\+\d+-aarch64-apple-darwin-install_only_stripped\.tar\.gz$"#,
                      #"^cpython-3\.12\.\d+\+\d+-aarch64-apple-darwin-install_only\.tar\.gz$"#]
        var asset: GitHubAsset?
        for pattern in wanted where asset == nil {
            asset = rel.assets.first { $0.name.range(of: pattern, options: .regularExpression) != nil }
        }
        guard let asset, let url = URL(string: asset.browser_download_url) else {
            throw NSError(domain: "Neo", code: 1, userInfo: [NSLocalizedDescriptionKey: "No encontré Python para Apple Silicon en \(rel.tag_name)."])
        }
        progress("Descargando Python (unos 20 MB)…")
        let (tmp, _) = try await URLSession.shared.download(from: url)
        let fm = FileManager.default
        let root = kHome.appendingPathComponent("NeoEngine")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent(asset.name)
        try? fm.removeItem(at: archive)
        try fm.moveItem(at: tmp, to: archive)
        // Verificación con la lista de sumas SHA-256 que publica el mismo proyecto.
        if let sums = rel.assets.first(where: { $0.name == "SHA256SUMS" }), let su = URL(string: sums.browser_download_url),
           let res = try? await URLSession.shared.data(from: su), let text = String(data: res.0, encoding: .utf8) {
            let digest = sha256(archive)
            let line = text.split(separator: "\n").first { $0.hasSuffix(asset.name) }
            if let line, let digest, !line.lowercased().hasPrefix(digest) {
                try? fm.removeItem(at: archive)
                throw NSError(domain: "Neo", code: 2, userInfo: [NSLocalizedDescriptionKey: "La descarga de Python vino dañada. Probá de nuevo."])
            }
        }
        progress("Instalando Python…")
        try? fm.removeItem(at: root.appendingPathComponent("python"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xzf", archive.path, "-C", root.path]
        try p.run()
        p.waitUntilExit()
        try? fm.removeItem(at: archive)
        guard p.terminationStatus == 0, fm.isExecutableFile(atPath: kPortablePython) else {
            throw NSError(domain: "Neo", code: 3, userInfo: [NSLocalizedDescriptionKey: "No pude instalar Python."])
        }
    }

    static func sha256(_ url: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        p.arguments = ["-a", "256", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        do { try p.run() } catch { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return out.split(separator: " ").first.map { String($0).lowercased() }
    }
}

/// Las tareas largas corren aparte de la app (así siguen aunque la cierres) y macOS no les deja leer
/// Descargas, Escritorio ni Documentos: «Operación no permitida». La app sí puede leer el archivo que
/// elegiste, así que lo copia a NeoEngine/entrada (en el mismo disco la copia es instantánea).
func stageForTask(_ url: URL) -> URL? {
    let fm = FileManager.default
    let dir = kHome.appendingPathComponent("NeoEngine/entrada", isDirectory: true)
    let dest = dir.appendingPathComponent(url.lastPathComponent)
    if url.standardizedFileURL.path == dest.standardizedFileURL.path { return url }
    do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: url, to: dest)
        return dest
    } catch {
        return nil
    }
}

func pickFile(title: String, extensions: [String]) -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedFileTypes = extensions
    return panel.runModal() == .OK ? panel.url : nil
}

struct SetupStepRow<Actions: View>: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    let job: EpicJob?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? Color.green.opacity(0.2) : Theme.card).frame(width: 34, height: 34)
                if done {
                    Image(systemName: "checkmark").font(.headline).foregroundColor(.green)
                } else {
                    Text("\(number)").font(.headline).foregroundColor(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let j = job, j.running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(j.text ?? "Trabajando…").font(.callout)
                    }
                } else if let j = job, j.failed, let t = j.text, !done {
                    Label(t, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !done && job?.running != true {
                    HStack(spacing: 10) { actions() }.padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct SetupView: View {
    @EnvironmentObject var backend: Backend

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(systemName: "sparkles").font(.system(size: 30)).foregroundColor(kAccent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bienvenido a Neo Launcher").font(.largeTitle.bold())
                        Text("Unos pasos y vas a poder jugar juegos de Windows en tu Mac. Todo se hace desde acá, sin Terminal.")
                            .font(.title3).foregroundColor(.secondary)
                    }
                }
                .padding(.bottom, 6)
                let s = backend.setup
                SetupStepRow(number: 1, title: "Python",
                             detail: "Neo Launcher lo usa por dentro. Si tu Mac no lo tiene, se baja una versión portátil (unos 20 MB).",
                             done: backend.pythonReady, job: nil) {
                    if let msg = backend.pythonStatus {
                        HStack(spacing: 8) {
                            if backend.pythonBusy { ProgressView().controlSize(.small) }
                            Text(msg).font(.callout).foregroundColor(backend.pythonBusy ? .primary : .orange)
                        }
                    }
                    if !backend.pythonBusy {
                        Button("Preparar Python") { backend.installPython() }.buttonStyle(.borderedProminent)
                    }
                }
                SetupStepRow(number: 2, title: "Motor de juegos",
                             detail: kBundledMotorArchive != nil
                                ? "Viene adentro de la app: se instala en tu carpeta de usuario (unos 3 GB)."
                                : "Elegí el archivo «NeoEngine-motor.tar.xz» que te pasaron con la app.",
                             done: s?.engine == true, job: s?.job("setup-motor")) {
                    if let a = kBundledMotorArchive {
                        Button("Instalar motor") { backend.setupMotor(a) }
                            .buttonStyle(.borderedProminent).disabled(!backend.pythonReady)
                    } else {
                        Button("Elegir archivo del motor…") {
                            if let u = pickFile(title: "Elegí NeoEngine-motor.tar.xz", extensions: ["xz"]) { backend.setupMotor(u) }
                        }
                        .buttonStyle(.borderedProminent).disabled(!backend.pythonReady)
                    }
                }
                SetupStepRow(number: 3, title: "D3DMetal (de Apple)",
                             detail: "Es lo que convierte los gráficos de DirectX a Metal. Apple no deja repartirlo, así que lo bajás vos gratis: entrá con tu Apple ID, bajá «Game Porting Toolkit» (archivo .dmg) y elegilo acá.",
                             done: !(s?.d3dmetal ?? "").isEmpty, job: s?.job("setup-gptk")) {
                    Button("Abrir la página de Apple") {
                        if let u = URL(string: s?.gptk_page ?? "https://developer.apple.com/games/game-porting-toolkit/") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    Button("Elegir el archivo descargado…") {
                        if let u = pickFile(title: "Elegí el .dmg de Game Porting Toolkit", extensions: ["dmg"]) { backend.setupGPTK(u) }
                    }
                    .buttonStyle(.borderedProminent).disabled(s?.engine != true)
                }
                SetupStepRow(number: 4, title: "Steam",
                             detail: "Se crea una botella de Windows y se instala Steam adentro. Después se abre para que inicies sesión (la primera vez se actualiza solo, unos minutos).",
                             done: s?.steam == true && s?.job("setup-steam")?.running != true,
                             job: s?.job("setup-steam")) {
                    Button("Instalar Steam") { backend.setupSteam() }
                        .buttonStyle(.borderedProminent).disabled(s?.engine != true)
                }
                if let s, s.free_gb < 15 {
                    Label(String(format: "Te quedan %.0f GB libres: el motor y Steam ocupan unos 10 GB, más tus juegos.", s.free_gb),
                          systemImage: "externaldrive.badge.exclamationmark")
                        .foregroundColor(.orange)
                }
                if s?.ready == true {
                    HStack {
                        Label(s?.steam_logged == true ? "¡Todo listo!" : "¡Listo! Iniciá sesión en Steam para ver tus juegos.",
                              systemImage: "checkmark.seal.fill").foregroundColor(.green).font(.headline)
                        Spacer()
                        Button("Empezar") { Task { await backend.refreshAll() } }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
    }
}

struct ShareSettings: View {
    @EnvironmentObject var backend: Backend

    var body: some View {
        let job = backend.setup?.job("setup-paquete")
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Empaquetar para compartir")
                    Text("Arma en el Escritorio la carpeta «Neo Launcher para compartir»: la app con el motor adentro (sin los archivos de Apple, que cada uno baja), el código fuente que pide la licencia de Wine y las instrucciones. Tarda unos 10 minutos y necesita unos 6 GB libres.")
                        .font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if job?.running == true {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Empaquetar") { backend.packageForSharing() }
                }
            }
            if let j = job {
                if j.running {
                    Text(j.text ?? "Trabajando…").font(.caption)
                } else if j.failed, let t = j.text {
                    Text(t).font(.caption).foregroundColor(.orange)
                } else if j.state == "ok" {
                    HStack {
                        Label("Paquete listo", systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.caption)
                        Button("Mostrar carpeta") {
                            let d = kHome.appendingPathComponent("Desktop/Neo Launcher para compartir")
                            NSWorkspace.shared.activateFileViewerSelecting([d])
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}
