// VPN Бюро — значок-капля в строке меню для своего VPN-сервера (движок Xray в ~/.vpn-buro).
// Само ничего не туннелирует: ставит движок, переключает его файлы, перезапускает его службу launchd
// и показывает, куда идёт соединение. Движок работает и без этого приложения.
// Собирается под macOS 12+ (Intel и Apple), см. build.sh.
import AppKit

let APP_VERSION = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
let env = ProcessInfo.processInfo.environment
let D = env["VB_D"] ?? (NSHomeDirectory() + "/.vpn-buro")
let LABEL = env["VB_LABEL"] ?? "app.vpnburo.engine"
let SKIP_PROXY_CHECK = env["VB_NO_PROXY_CHECK"] == "1"  // для проверки на чужом Маке
let HTTP_PROXY = "http://127.0.0.1:10819"
let API = "127.0.0.1:10817"
let API_TUN = "127.0.0.1:10816"   // справка движка службы «весь трафик»
let GUARD_PLIST = "/Library/LaunchDaemons/app.vpnburo.proxy-guard.plist"
let GUARD_SCRIPT = "/Library/Application Support/VPN-Buro/proxy-guard.sh"
let ENGINE_PLIST = env["VB_PLIST"] ?? (NSHomeDirectory() + "/Library/LaunchAgents/\(LABEL).plist")
// «Весь трафик» (TUN): служба под root, ставится вместе со сторожем прокси (engine/tun-helper.sh).
let SYS_DIR = "/Library/Application Support/VPN-Buro"
let TUN_PLIST = "/Library/LaunchDaemons/app.vpnburo.tun.plist"
let TUN_STATUS = SYS_DIR + "/tun-status"
let SYS_VERSION = "3"

// MARK: - Мелочи

@discardableResult
func sh(_ path: String, _ args: [String], extraEnv: [String: String] = [:]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var e = ProcessInfo.processInfo.environment
    for (k, v) in extraEnv { e[k] = v }
    p.environment = e
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func readText(_ name: String) -> String {
    ((try? String(contentsOfFile: D + "/" + name, encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

func writeText(_ name: String, _ text: String) {
    // Не «атомарно»: за файлом mode следит сторож прокси (launchd WatchPaths), подмена файла сбила бы слежку.
    try? (text + "\n").write(toFile: D + "/" + name, atomically: false, encoding: .utf8)
}

func readJSON(_ name: String) -> Any? {
    guard let d = FileManager.default.contents(atPath: D + "/" + name) else { return nil }
    return try? JSONSerialization.jsonObject(with: d)
}

/// Имя входа по адресу сервера — как он назван в подписке или ключе.
func placeName(_ address: String) -> String {
    remarkFor(address: address) ?? address
}

func flag(_ code: String) -> String {
    let base: UInt32 = 127397
    var s = ""
    for u in code.uppercased().unicodeScalars {
        guard let f = UnicodeScalar(base + u.value) else { return "" }
        s.unicodeScalars.append(f)
    }
    return s
}

func countryName(_ code: String) -> String {
    let names = ["NL": "Нидерланды", "US": "США", "RU": "Россия", "FI": "Финляндия",
                 "DE": "Германия", "GB": "Великобритания", "FR": "Франция", "SE": "Швеция"]
    return flag(code) + " " + (names[code] ?? code)
}

/// Профиль из подписки: имя и короткое описание (протокол или «сам выбирает»).
struct Profile {
    let remark: String
    let entry: String   // описание входа
    let isAuto: Bool
}

func proxyAddress(_ outbound: [String: Any]) -> String? {
    guard let s = outbound["settings"] as? [String: Any] else { return nil }
    if let v = s["vnext"] as? [[String: Any]], let a = v.first?["address"] as? String { return a }
    return s["address"] as? String
}

func loadProfiles() -> [Profile] {
    guard let arr = readJSON("sub.json") as? [[String: Any]] else { return [] }
    return arr.compactMap { c in
        guard let r = c["remarks"] as? String else { return nil }
        let routing = c["routing"] as? [String: Any]
        let auto = !((routing?["balancers"] as? [Any]) ?? []).isEmpty
        if auto { return Profile(remark: r, entry: "сам выбирает лучший вход", isAuto: true) }
        let obs = (c["outbounds"] as? [[String: Any]]) ?? []
        let first = obs.first { ($0["tag"] as? String) == "proxy" } ?? obs.first ?? [:]
        return Profile(remark: r, entry: protoLabel(first), isAuto: false)
    }
}

// MARK: - Состояние

struct Status {
    var on = false
    var running = false
    var checked = false
    var exitCode: String? = nil     // NL, US…
    var exitIP: String? = nil
    var aiCode: String? = nil
    var aiBlocked = false
    var entry: String? = nil        // имя сервера-входа
    var tun = false                 // работает «весь трафик»
    var tunProblem: String? = nil   // служба TUN не поднялась — почему
    var checkedAt: Date? = nil
}

func trace(_ url: String, timeout: Int) -> [String: String]? {
    let (rc, out) = sh("/usr/bin/curl", ["-s", "-m", String(timeout), "-x", HTTP_PROXY, url])
    guard rc == 0 else { return nil }
    var d: [String: String] = [:]
    for line in out.split(separator: "\n") {
        let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { d[kv[0]] = kv[1] }
    }
    return d["loc"] == nil ? nil : d
}

func engineRunning() -> Bool {
    let (rc, out) = sh("/bin/launchctl", ["print", "gui/\(getuid())/\(LABEL)"])
    return rc == 0 && out.contains("pid = ")
}

/// Какой вход сейчас работает: у одиночного профиля — адрес сервера, у «Авто» — спрашиваем движок.
func currentEntry() -> String? {
    guard let c = readJSON("config-on.json") as? [String: Any] else { return nil }
    let obs = (c["outbounds"] as? [[String: Any]]) ?? []
    func place(tag: String) -> String? {
        obs.first { ($0["tag"] as? String) == tag }.flatMap(proxyAddress).map(placeName)
    }
    let routing = c["routing"] as? [String: Any]
    if ((routing?["balancers"] as? [Any]) ?? []).isEmpty {
        return place(tag: "proxy") ?? obs.first.flatMap(proxyAddress).map(placeName)
    }
    var (rc, out) = sh(D + "/xray", ["api", "bi", "--server=" + (tunActive() ? API_TUN : API), "auto"])
    if rc != 0 { (rc, out) = sh(D + "/xray", ["api", "bi", "--server=" + (tunActive() ? API : API_TUN), "auto"]) }
    guard rc == 0 else { return nil }
    // В выводе: «- Selects:» и дальше «1   s2» — первый и есть выбранный.
    var after = false
    for line in out.split(separator: "\n") {
        if line.contains("Selects:") { after = true; continue }
        if after {
            let parts = line.split(separator: " ").map(String.init)
            if parts.count >= 2, let p = place(tag: parts[1]) { return p }
        }
    }
    return nil
}

func aiBlockedInConfig() -> Bool {
    guard let c = readJSON("config-on.json") as? [String: Any],
          let rules = (c["routing"] as? [String: Any])?["rules"] as? [[String: Any]] else { return false }
    return rules.contains { r in
        (r["outboundTag"] as? String) == "block" && ((r["domain"] as? [String]) ?? []).contains("domain:claude.ai")
    }
}

/// Движок пользователя должен смотреть на нужные настройки: при TUN — «напрямую», без него — VPN.
/// Например, службу TUN удалили, а движок остался «напрямую» — без этого VPN бы молча пропал.
/// Пока «весь трафик» не поднялся (или упал), движок пользователя держит VPN сам — браузер не остаётся без VPN.
func syncEngineLink() {
    guard readText("mode") == "on" else { return }
    let want = D + (tunActive() ? "/config-off.json" : "/config-on.json")
    let now = (try? FileManager.default.destinationOfSymbolicLink(atPath: D + "/config.json")) ?? ""
    if now != want { setMode(true); Thread.sleep(forTimeInterval: 3) }
}

func checkStatus() -> Status {
    var s = Status()
    s.on = readText("mode") == "on"
    if s.on && useTun() {
        var st = tunStatus()
        for _ in 0..<8 where st != "up" && !st.hasPrefix("error") { Thread.sleep(forTimeInterval: 1); st = tunStatus() }
        if st == "up" { s.tun = true }
        else { s.tunProblem = st.hasPrefix("error ") ? String(st.dropFirst(6)) : "служба не отвечает" }
    }
    syncEngineLink()
    s.running = engineRunning()
    if s.on && s.running {
        var t = trace("https://www.cloudflare.com/cdn-cgi/trace", timeout: 12)
        if t == nil { Thread.sleep(forTimeInterval: 2); t = trace("https://www.cloudflare.com/cdn-cgi/trace", timeout: 15) }
        s.exitCode = t?["loc"]; s.exitIP = t?["ip"]
        s.aiBlocked = aiBlockedInConfig()
        if !s.aiBlocked && t != nil { s.aiCode = trace("https://claude.ai/cdn-cgi/trace", timeout: 10)?["loc"] }
        s.entry = currentEntry()
    }
    s.checked = true
    s.checkedAt = Date()
    return s
}

// MARK: - Действия с движком

/// Режим: весь трафик через TUN (по умолчанию) или только системный прокси.
func wantTun() -> Bool { readText("net") != "proxy" }
/// Служба «весь трафик» стоит (может быть и устаревшей — см. tunUpToDate).
func tunInstalled() -> Bool {
    FileManager.default.fileExists(atPath: TUN_PLIST) && (try? String(contentsOfFile: SYS_DIR + "/version", encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) == SYS_VERSION
}
/// TUN сейчас в деле: выбран и служба стоит. Иначе работаем через прокси, как раньше.
func useTun() -> Bool { wantTun() && tunInstalled() && (!TEST_RUN || env["VB_TUN_TEST"] == "1") }
/// TUN выбран и служба сейчас держит его поднятым.
func tunActive() -> Bool { useTun() && tunStatus() == "up" }

/// Копия движка у службы та же, что в папке движка (после обновления движка её надо переставить с паролем).
var shaCache: [String: (Date, String)] = [:]
func cachedSHA(_ path: String) -> String? {
    guard let m = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
    if let c = shaCache[path], c.0 == m { return c.1 }
    guard let h = sha256File(path) else { return nil }
    shaCache[path] = (m, h); return h
}
func tunUpToDate() -> Bool {
    tunInstalled() && cachedSHA(SYS_DIR + "/engine/xray") == cachedSHA(D + "/xray")
        && cachedSHA(SYS_DIR + "/tun-helper.sh") == cachedSHA(D + "/tun-helper.sh")
}
/// Что пишет служба TUN: «up», «off» или «error …».
func tunStatus() -> String {
    ((try? String(contentsOfFile: TUN_STATUS, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}

func setMode(_ on: Bool) {
    writeText("mode", on ? "on" : "off")
    // При TUN движок пользователя работает «напрямую»: прокси браузера уходит в TUN, а VPN держит служба.
    let vpnHere = on && !tunActive()
    let link = D + "/config.json"
    try? FileManager.default.removeItem(atPath: link)
    try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: D + (vpnHere ? "/config-on.json" : "/config-off.json"))
    sh("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(LABEL)"])
}

/// Переключить режим: весь трафик или только прокси. Движок перезапускается с нужными настройками.
func setNetMode(tun: Bool) {
    writeText("net", tun ? "tun" : "proxy")
    Thread.sleep(forTimeInterval: 3)   // служба TUN успевает остановиться или подняться и освободить порт справки
    if readText("mode") == "on" { setMode(true) }
}

func engineLoaded() -> Bool {
    sh("/bin/launchctl", ["print", "gui/\(getuid())/\(LABEL)"]).0 == 0
}

/// Запуск значка = запуск всего: если движок остановлен «Выйти» (или не загружен) — поднять его
/// и вернуть прежний режим; сторож прокси увидит mode и включит прокси обратно.
func startEngineIfNeeded() -> Bool {
    let m = readText("mode")
    let loaded = engineLoaded()
    if m != "quit" && loaded { return false }
    if !loaded { sh("/bin/launchctl", ["bootstrap", "gui/\(getuid())", ENGINE_PLIST]) }
    Thread.sleep(forTimeInterval: 1)
    let before = readText("mode-before-quit")
    let restore = m == "quit" || m.isEmpty ? (before.isEmpty ? "on" : before) : m
    setMode(restore == "on")
    Thread.sleep(forTimeInterval: 2)
    return true
}

/// Прокси Мака сейчас указывает на наш движок?
func proxyPointsToUs() -> Bool {
    let p = sh("/usr/sbin/scutil", ["--proxy"]).1
    return p.contains("HTTPEnable : 1") && p.contains("HTTPPort : 10819")
}

func guardKnowsQuit() -> Bool {
    ((try? String(contentsOfFile: GUARD_SCRIPT, encoding: .utf8)) ?? "").contains("quit")
}

/// «Выйти»: сторож выключает прокси, потом останавливаем движок. nil — можно закрываться, иначе причина.
func shutdownEngine() -> String? {
    let prev = readText("mode")
    if prev == "on" || prev == "off" { writeText("mode-before-quit", prev) }
    writeText("mode", "quit")
    if !SKIP_PROXY_CHECK && proxyPointsToUs() {
        var ok = false
        for _ in 0..<30 { Thread.sleep(forTimeInterval: 1); if !proxyPointsToUs() { ok = true; break } }
        if !ok {
            writeText("mode", prev.isEmpty ? "on" : prev)
            return "Прокси не выключился — VPN оставлен работать, иначе пропал бы интернет"
        }
    }
    sh("/bin/launchctl", ["bootout", "gui/\(getuid())/\(LABEL)"])
    return nil
}

func runUpdate(_ args: [String]) -> String {
    sh("/bin/bash", [D + "/update.sh"] + args, extraEnv: ["VB_D": D, "VB_LABEL": LABEL]).1
}

/// Выбор профиля: запомнить, пересобрать настройки из сохранённой подписки, включить VPN.
func switchProfile(_ remark: String) -> String? {
    writeText("profile", remark)
    let out = runUpdate(["--offline", "--no-restart"])
    if out.contains("не прошли проверку") || out.contains("не разобрал") {
        return "Не получилось переключить — остался прежний профиль"
    }
    setMode(true)
    Thread.sleep(forTimeInterval: 3)
    if readText("profile-used") != remark { return "Этого профиля нет в подписке — включён «\(readText("profile-used"))»" }
    return nil
}

func systemProxyOn() -> Bool {
    sh("/usr/sbin/scutil", ["--proxy"]).1.contains("HTTPEnable : 1")
}

// MARK: - Приложение

final class Hub: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let work = DispatchQueue(label: "app.vpnburo.hub.work")
    var status = Status()
    var busy: String? = nil          // «Переключаю…» и т.п.
    var note: String? = nil          // итог последнего действия
    var profiles: [Profile] = []
    var timer: Timer?
    let mascot = Mascot()            // капля в строке меню и островок под ней (mascot.swift)
    var wasConnected: Bool? = nil    // для «связь пропала / вернулась»
    lazy var updater = Updater(work: work)   // самообновление из GitHub Releases (updater.swift)

    func applicationDidFinishLaunching(_ n: Notification) {
        // Вторая копия (например, перезапуск после обновления наложился) — тихо выйти.
        if env["VB_D"] == nil, Bundle.main.bundleIdentifier == "app.vpnburo.hub",
           NSRunningApplication.runningApplications(withBundleIdentifier: "app.vpnburo.hub").count > 1 { exit(0) }
        installEditMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        // Нажатие на значок — окно-капля; правый клик или ⌥-клик — прежнее меню (запасное).
        if let b = item.button {
            b.target = self
            b.action = #selector(iconClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        mascot.attach(item)
        mascot.onAction = { [weak self] a in self?.panelAction(a) }
        mascot.onClosed = { [weak self] in self?.installUpdateIfIdle(after: 1) }
        profiles = loadProfiles()
        status.on = readText("mode") == "on"
        render()
        if !FileManager.default.fileExists(atPath: D + "/xray") {
            // Движок лежит в приложении — ставим его сами.
            guard hasBundledEngine() else { note = "Движок VPN не установлен (\(D))"; render(); return }
            if let e = installEngineFromBundle() { note = "Не получилось поставить движок: " + e; render(); return }
        }
        if ensureAppHome() { exit(0) }   // открыли из «Загрузок» — дальше работает копия в «Программах»
        tidyEngineFolder()
        let m = readText("mode")
        let willBeOn = m == "on" || ((m == "quit" || m.isEmpty) && readText("mode-before-quit") != "off")
        if willBeOn { connecting("Запускаю VPN…") }
        perform("Запускаю VPN…", then: { _ in
            if willBeOn || self.status.on { self.announce(connect: true) }
            if let from = self.updater.takeUpdatedFrom() {
                DispatchQueue.main.asyncAfter(deadline: .now() + (willBeOn ? 4.5 : 0.5)) {
                    self.mascot.show(Card(kind: .connected, title: "VPN Бюро обновился", sub: "Версия \(APP_VERSION) (была \(from))"), hold: 3)
                }
            }
        }) {
            _ = startEngineIfNeeded()
            if loadProfiles().isEmpty && hasSubscription() { _ = runUpdate([]) }
            return nil
        }
        if !hasSubscription() {   // своей ссылки ещё нет — сразу спросить
            askLinkWhenIdle(after: 1.2)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self?.refresh() }
        }
    }

    var ticks = 0
    func tick() {
        ticks += 1
        // Обновление: проверка через 2 минуты после запуска и потом раз в 6 часов; установка — когда никто не мешает.
        if updater.autoUpdate, !updater.running, updater.lastCheck.map({ Date().timeIntervalSince($0) > 6 * 3600 }) ?? (ticks >= 2) {
            updater.check(manual: false) { _ in self.installUpdateIfIdle(after: 0) }
        }
        installUpdateIfIdle(after: 0)
        // Подписку раз в час обновляет служба app.vpnburo.engine-update; если она почему-то молчит больше 3 часов — сами.
        if hasSubscription(), let age = subAge(), age > 3 * 3600, busy == nil { updateSubscription(silent: true); return }
        if ticks % 2 == 0 || !(status.exitCode != nil) { refresh() }
    }

    func subAge() -> TimeInterval? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: D + "/sub.json"),
              let m = a[.modificationDate] as? Date else { return nil }
        return Date().timeIntervalSince(m)
    }

    @objc func iconClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.option) == true || e?.modifierFlags.contains(.control) == true {
            mascot.hide(fast: true)
            item.menu = menu
            item.button?.performClick(nil)   // меню открывается и ждёт выбора
            return
        }
        if !mascot.isOpen {
            note = nil   // старый итог не показываем
            profiles = loadProfiles(); render()
            if busy == nil, (status.checkedAt.map { Date().timeIntervalSince($0) > 15 } ?? true) { refresh() }
        }
        mascot.toggleExpanded()
    }

    func menuDidClose(_ m: NSMenu) {
        DispatchQueue.main.async { self.item.menu = nil }   // дальше снова окно-капля
    }

    /// Поставить скачанную и проверенную версию, если окно закрыто и ничего не делается.
    func installUpdateIfIdle(after delay: Double) {
        guard updater.ready != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard self.updater.ready != nil else { return }
            guard self.busy == nil, !self.mascot.isOpen, self.mascot.phase == .hidden else {
                self.installUpdateIfIdle(after: 5)   // занято — попробовать чуть позже
                return
            }
            if let e = self.updater.installReady() { self.note = "Обновление: " + e; self.render() }
        }
    }

    @objc func checkAppUpdate() {
        note = "Проверяю обновления…"; render()
        updater.check(manual: true) { msg in
            self.note = msg; self.render()
            if env["VB_TESTUPDATE"] != nil { print("[обновление] " + msg) }
            self.installUpdateIfIdle(after: 0.5)
            if env["VB_TESTUPDATE"] != nil && self.updater.ready == nil { exit(0) }
        }
    }

    func panelAction(_ a: PanelAction) {
        switch a {
        case .appUpdate: updatesDialog()
        case .link: askLink()
        case .server: askServer()
        case .netMode: netModeDialog()
        case .toggle: toggle()
        case .pick(let r): pick(r)
        case .update: updateSubscription(silent: false)
        case .check: checkNow()
        case .restart: restartEngine()
        case .quit: quit()
        case .spare, .none: break
        }
    }

    /// Что показывает окно-капля.
    func panelModel() -> PanelModel {
        var m = PanelModel()
        let s = status
        let used = readText("profile-used")
        m.on = s.on
        m.busy = busy != nil
        m.version = "VPN Бюро " + APP_VERSION + (updater.autoUpdate ? " · обновляется само" : " · обновления вручную") + " · правый клик — простое меню"
        m.needLink = !hasSubscription()
        m.linkRow = !m.needLink
        m.serverRow = FileManager.default.fileExists(atPath: SERVER_SCRIPT)
        m.footerHover = "Обновления…"
        m.netRow = wantTun() ? "весь трафик" : "только прокси"
        if m.needLink && busy == nil {
            m.kind = .off; m.title = "Подключите свой сервер"; m.sub = "«Свой сервер» — по IP и паролю"; m.sub2 = "или вставьте свою ссылку или ключ"
        } else if let b = busy, !(b == "Проверяю связь…" && s.checked) {
            m.kind = .connecting; m.title = b; m.sub = used
        } else if !s.on {
            m.kind = .off; m.title = "VPN выключен"; m.sub = "Интернет идёт напрямую"; m.sub2 = "Включить — переключатель справа"
        } else if let p = s.tunProblem, s.checked, s.exitCode == nil {
            m.kind = .error; m.title = "Весь трафик не включился"; m.sub = p; m.sub2 = "Режим → «Только прокси» или «Перезапустить движок»"
        } else if !s.running && s.checked {
            m.kind = .error; m.title = "Движок VPN не запущен"; m.sub = "Нажмите «Перезапустить движок»"
        } else if let code = s.exitCode {
            m.kind = .connected; m.title = "Подключено"; m.sub = (s.entry ?? "VPN") + "  →  " + countryName(code)
            m.sub2 = s.aiBlocked ? "ИИ (Claude, ChatGPT) в этом профиле закрыты" : (s.aiCode.map { "ИИ (Claude, ChatGPT): " + countryName($0) } ?? "")
            if let p = s.tunProblem { m.sub2 = "⚠️ Весь трафик не включился (" + p + ") — пока работает только прокси" }
        } else if s.checked {
            m.kind = .error; m.title = "Связи через VPN нет"; m.sub = "Выберите «⚡ Авто»"; m.sub2 = "или нажмите «Обновить подписку»"
        } else {
            m.kind = .connecting; m.title = "Проверяю связь…"; m.sub = used
        }
        if busy == "Проверяю связь…" && s.checked { m.checking = true; m.sub2 = "Проверяю связь…" }
        m.note = note
        m.profiles = profiles.map {
            PanelProfile(remark: $0.remark, detail: $0.isAuto ? "сам выбирает" : $0.entry, selected: $0.remark == used)
        }
        m.subInfo = subAge().map { human(Date().addingTimeInterval(-$0)) } ?? ""
        m.exitIP = s.exitIP
        return m
    }

    func menuWillOpen(_ m: NSMenu) {
        mascot.hide(fast: true)
        profiles = loadProfiles()
        render()
        if busy == nil, (status.checkedAt.map { Date().timeIntervalSince($0) > 15 } ?? true) { refresh() }
    }

    // Фоновая работа: одна за раз, по окончании — перепроверка.
    func perform(_ title: String, then: ((String?) -> Void)? = nil, _ job: @escaping () -> String?) {
        guard busy == nil else { return }
        busy = title; note = nil; render()
        work.async {
            let msg = job()
            let st = checkStatus()
            DispatchQueue.main.async {
                self.busy = nil; self.note = msg; self.status = st
                self.wasConnected = st.on && st.exitCode != nil
                self.profiles = loadProfiles(); self.render()
                self.debugHooks()
                then?(msg)
            }
        }
    }

    /// Короткое окошко с итогом — меню после нажатия закрывается, и без него не видно, что что-то произошло.
    func tell(_ title: String, _ text: String) {
        if env["VB_SNAP"] != nil || env["VB_DUMPMENU"] != nil || env["VB_TESTQUIT"] != nil || env["VB_TESTCHECK"] != nil || env["VB_TESTLINK"] != nil || env["VB_TESTUNINSTALL"] != nil || env["VB_TESTSERVER"] != nil {
            print("[окошко] " + title + " | " + text.replacingOccurrences(of: "\n", with: " / "))
            if env["VB_TESTCHECK"] != nil { exit(0) }
            return
        }
        if mascot.isOpen {
            note = title.hasPrefix("✅") || title.hasPrefix("⚠️") ? title : "✓ " + title
            render()
            if status.on && status.exitCode != nil { mascot.show(Card(kind: .connected), hold: nil) }   // мелькнуть
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = dropIcon()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Хорошо")
        a.runModal()
    }

    func statusText(_ s: Status) -> (String, String) {
        if !s.on { return ("VPN выключен", "Интернет идёт напрямую, без VPN.") }
        if let p = s.tunProblem, s.exitCode == nil { return ("⚠️ Весь трафик не включился", p + ". Переключите режим на «Только прокси» или перезапустите движок.") }
        guard let code = s.exitCode else {
            return ("⚠️ Связи через VPN нет", "Выберите «⚡ Авто» или нажмите «Обновить подписку». Если не поможет — проверьте, работает ли сервер.")
        }
        var t = "Вход: " + (s.entry ?? "—") + " · Выход: " + countryName(code) + (s.tun ? "\nЧерез VPN идёт весь трафик." : "\nЧерез VPN идут программы, которые слушают системный прокси.")
        if let p = s.tunProblem { t += "\n⚠️ Весь трафик не включился: " + p + ". Пока через VPN идут только программы, которые слушают системный прокси." }
        if s.aiBlocked { t += "\nClaude и ChatGPT в этом профиле закрыты (так задумано)." }
        else if let ai = s.aiCode { t += "\nClaude и ChatGPT: " + countryName(ai) }
        return ("✅ Связь есть", t)
    }

    func refresh() {
        guard busy == nil else { return }
        busy = "Проверяю связь…"; render()
        work.async {
            let st = checkStatus()
            DispatchQueue.main.async {
                self.busy = nil; self.status = st; self.render()
                self.noteTransition()
                self.debugHooks()
            }
        }
    }

    /// Для показа: открыть меню и сохранить картинки своих окон (значок и меню) в папку VB_SNAP.
    func snapMenu(_ dir: String) {
        let t = Timer(timeInterval: 1.5, repeats: false) { _ in
            var n = 0
            for w in NSApp.windows where w.isVisible {
                guard let v = w.contentView?.superview ?? w.contentView else { continue }
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                n += 1
                if w.frame.height < 50 {   // значок: белый на прозрачном — подложить строку меню
                    let img = NSImage(size: NSSize(width: v.bounds.width + 24, height: v.bounds.height))
                    img.lockFocus()
                    NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
                    NSRect(origin: .zero, size: img.size).fill()
                    rep.draw(in: NSRect(x: 12, y: 0, width: v.bounds.width, height: v.bounds.height))
                    img.unlockFocus()
                    if let t = img.tiffRepresentation, let r2 = NSBitmapImageRep(data: t) {
                        try? r2.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/icon\(n).png"))
                    }
                    continue
                }
                let name = "\(dir)/w\(n)-\(Int(w.frame.width))x\(Int(w.frame.height)).png"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: name))
            }
            self.menu.cancelTracking()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
        }
        RunLoop.main.add(t, forMode: .common)
        DispatchQueue.main.async { self.item.menu = self.menu; self.item.button?.performClick(nil) }
    }

    /// Для проверки: снимки живого островка и значка по ходу анимации (VB_SNAPISLAND=папка).
    func snapIsland(_ dir: String) {
        var n = 0
        for d in [0.15, 0.45, 0.75, 1.2, 2.2, 3.1, 3.35, 3.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                n += 1
                for (name, w) in [("island", self.mascot.panel), ("icon", self.item.button?.window)] {
                    guard let w = w, let v = w.contentView?.superview ?? w.contentView,
                          let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(n)-\(name)\(w.isVisible ? "" : "-скрыт").png"))
                }
                print(String(format: "%.2f c: фаза=%@ значок=%@ рамка=%@", d, "\(self.mascot.phase)", "\(self.mascot.icon)", NSStringFromRect(self.mascot.panel?.frame ?? .zero)))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { exit(0) }
    }

    func snapPanel(_ dir: String) {
        func snap(_ name: String) {
            guard let w = mascot.panel, let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            print(name, "открыто=\(mascot.isOpen) окно=\(NSStringFromRect(w.frame)) заметка=\(note ?? "-")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            self.iconClicked()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { snap("1-вытекает") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { snap("2-открыто"); self.panelAction(.check) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { snap("3-проверяю") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) { snap("4-итог-проверки") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9.5) { self.mascot.hide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.2) { print("после закрытия: открыто=\(self.mascot.isOpen) видно=\(self.mascot.panel?.isVisible ?? false)"); exit(0) }
        }
    }

    var hooked = false
    func debugHooks() {
        if hooked { return }; hooked = true
        if let dir = env["VB_SNAP"] { snapMenu(dir) }
        if let dir = env["VB_SNAPISLAND"] { snapIsland(dir) }
        if let dir = env["VB_SNAPPANEL"] { snapPanel(dir) }
        if env["VB_TESTUPDATE"] == "1" { checkAppUpdate() }
        if env["VB_DUMPMENU"] == "1" { dump(menu, ""); print("значок:", item.button?.title ?? ""); exit(0) }
        if env["VB_TESTQUIT"] == "1" { quit() }
        if env["VB_TESTCHECK"] == "1" { checkNow() }
        if env["VB_TESTCHECK"] == "update" { updateNow() }
        if env["VB_TESTUNINSTALL"] == "1" { uninstallDialog() }
        if env["VB_TESTLINK"] != nil && hasSubscription() { askLink() }
        if env["VB_TESTSERVER"] != nil && hasSubscription() { askServer() }
    }

    /// Для проверки: меню текстом (VB_DUMPMENU=1).
    func dump(_ m: NSMenu, _ pad: String) {
        for i in m.items {
            if i.isSeparatorItem { print(pad + "────"); continue }
            print(pad + (i.state == .on ? "✓ " : "  ") + i.title + (i.isEnabled ? "" : "  (серым)"))
            if let sm = i.submenu { dump(sm, pad + "      ") }
        }
    }

    // MARK: Островок

    func profileLabel() -> String {
        let p = readText("profile-used")
        return p.isEmpty ? "⚡ Авто" : p
    }

    func connecting(_ title: String, _ sub: String? = nil) {
        mascot.show(Card(kind: .connecting, title: title, sub: sub ?? profileLabel()), hold: nil)
    }

    func route(_ s: Status) -> String {
        (s.entry ?? "VPN") + "  →  " + countryName(s.exitCode ?? "")
    }

    /// Итог действия: подключено (капля «мелькает» и втягивается), выключено или не вышло.
    func announce(connect: Bool) {
        let s = status
        if !connect || !s.on {
            mascot.show(Card(kind: .off, title: "VPN выключен", sub: "Интернет идёт напрямую"), hold: 1.6)
        } else if s.exitCode != nil {
            mascot.show(Card(kind: .connected, title: "Подключено", sub: route(s)), hold: 2.3)
        } else {
            mascot.show(Card(kind: .error, title: "Не подключилось", sub: "Попробуйте «⚡ Авто» или «Обновить подписку»"), hold: 4.5)
        }
    }

    /// Сама по себе (без нажатий) связь пропала или вернулась — показать один раз.
    func noteTransition() {
        let now = status.on && status.exitCode != nil
        if let was = wasConnected {
            if was && !now && status.on {
                mascot.show(Card(kind: .error, title: "Связь через VPN пропала", sub: "Проверю ещё раз через минуту"), hold: 4)
            } else if !was && now {
                mascot.show(Card(kind: .connected, title: "Связь вернулась", sub: route(status)), hold: 2.3)
            }
        }
        wasConnected = now
    }

    @objc func toggle() {
        let on = !status.on
        if on && !FileManager.default.fileExists(atPath: D + "/config-on.json") { askLink(); return }
        if on { connecting("Подключаю VPN…") }
        perform(on ? "Включаю…" : "Выключаю…", then: { _ in self.announce(connect: on) }) {
            setMode(on)
            Thread.sleep(forTimeInterval: 3)
            return nil
        }
        if on { ensureSystemProxy() }
    }

    @objc func pickProfile(_ sender: NSMenuItem) {
        guard let remark = sender.representedObject as? String else { return }
        pick(remark)
    }

    func pick(_ remark: String) {
        connecting("Переключаю…", remark)
        perform("Переключаю на «\(remark)»…", then: { _ in self.announce(connect: true) }) { switchProfile(remark) }
        ensureSystemProxy()
    }

    @objc func updateNow() { updateSubscription(silent: false) }

    func updateSubscription(silent: Bool) {
        perform("Обновляю подписку…", then: silent ? nil : { msg in
            let (t, x) = self.statusText(self.status)
            self.tell(msg ?? "Подписка обновлена", t + "\n" + x)
        }) {
            let out = runUpdate([])
            if out.contains("подписка не скачалась") { return "Подписка не скачалась — работаю на прежних настройках" }
            if out.contains("не прошли проверку") || out.contains("не разобрал") { return "Подписка пришла с ошибкой — оставил прежние настройки" }
            if out.contains("настройки обновлены") {
                if readText("mode") == "on" { Thread.sleep(forTimeInterval: 3) }
                return silent ? nil : "Подписка обновлена, настройки новые"
            }
            return silent ? nil : "Подписка обновлена, изменений нет"
        }
    }

    @objc func checkNow() {
        guard busy == nil else { return }
        busy = "Проверяю связь…"; render()
        work.async {
            let st = checkStatus()
            DispatchQueue.main.async {
                self.busy = nil; self.status = st; self.render()
                self.noteTransition()
                let (t, x) = self.statusText(st)
                self.tell(t, x)
            }
        }
    }

    @objc func restartEngine() {
        let on = readText("mode") == "on"
        if on { connecting("Перезапускаю VPN…") }
        perform("Перезапускаю…", then: { _ in if on { self.announce(connect: true) } }) { setMode(on); Thread.sleep(forTimeInterval: 3); return nil }
    }

    /// Порядок в папке движка: читать её может только эта учётная запись; журнал движка не копится.
    func tidyEngineFolder() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: D)
        let log = D + "/xray.log"
        if let a = try? FileManager.default.attributesOfItem(atPath: log), let n = a[.size] as? Int, n > 20_000 {
            if let h = FileHandle(forWritingAtPath: log) { h.truncateFile(atOffset: 0); h.closeFile() }
        }
    }

    /// Выйти совсем: прокси выключается (сторож), движок останавливается, значок закрывается.
    /// Следующий запуск значка (или вход в систему) поднимает всё обратно.
    @objc func quit() {
        if !SKIP_PROXY_CHECK && proxyPointsToUs() && !guardKnowsQuit() {
            mascot.hide(fast: true)
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.icon = dropIcon()
            a.messageText = "Нужно один раз обновить сторожа прокси"
            a.informativeText = "Без этого при выходе пропал бы интернет. macOS спросит пароль от Мака."
            a.addButton(withTitle: "Обновить")
            a.addButton(withTitle: "Отмена")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            let cmd = "do shell script \"/bin/bash '\(D)/proxy-guard-install.sh' '\(D)/mode'\" with administrator privileges"
            guard sh("/usr/bin/osascript", ["-e", cmd]).0 == 0, guardKnowsQuit() else {
                note = "Сторож не обновлён — VPN оставлен работать"; render(); return
            }
        }
        guard busy == nil else { return }
        busy = "Выключаю VPN и закрываюсь…"; note = nil; render()
        work.async {
            let err = shutdownEngine()
            DispatchQueue.main.async {
                if let e = err { self.busy = nil; self.note = e; self.render(); return }
                NSApp.terminate(nil)
            }
        }
    }

    /// Системная часть (пароль Мака один раз): сторож прокси и служба «весь трафик».
    /// Спрашивает, если сторожа нет и прокси выключен, или если выбран «весь трафик», а служба не стоит или устарела.
    func ensureSystemProxy() {
        if SKIP_PROXY_CHECK { return }
        work.async {
            let needGuard = !systemProxyOn() && !FileManager.default.fileExists(atPath: GUARD_PLIST)
            let needTun = wantTun() && !tunUpToDate()
            guard needGuard || needTun else { return }
            let fresh = !tunInstalled()
            DispatchQueue.main.async {
                self.mascot.hide(fast: true)
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.icon = dropIcon()
                if needTun && fresh {
                    a.messageText = "Пустить через VPN весь трафик?"
                    a.informativeText = "Для этого нужна служба с правами администратора: она поднимает в системе VPN-интерфейс, и через него идут все программы, включая Терминал и игры. Сайты России по-прежнему идут напрямую. macOS спросит пароль от Мака один раз.\n\nБез неё через VPN пойдут только программы, которые слушают системный прокси (браузеры, Telegram)."
                    a.addButton(withTitle: "Включить")
                    a.addButton(withTitle: "Только прокси")
                } else if needTun {
                    a.messageText = "Обновить службу «весь трафик»"
                    a.informativeText = "Движок VPN обновился — его копию для режима «весь трафик» нужно переставить. macOS спросит пароль от Мака."
                    a.addButton(withTitle: "Обновить")
                    a.addButton(withTitle: "Не сейчас")
                } else {
                    a.messageText = "Браузер пока идёт мимо VPN"
                    a.informativeText = "Системный прокси выключен. Включить его и поставить сторожа, который будет держать его включённым? macOS спросит пароль от Мака."
                    a.addButton(withTitle: "Включить")
                    a.addButton(withTitle: "Не сейчас")
                }
                let answer = a.runModal()
                if answer != .alertFirstButtonReturn {
                    if needTun && fresh && answer == .alertSecondButtonReturn {   // «Только прокси» — запомнить и больше не спрашивать
                        self.work.async { setNetMode(tun: false); DispatchQueue.main.async { self.render(); if needGuard { self.ensureSystemProxy() } } }
                    }
                    return
                }
                self.installSystem(needTun: needTun)
            }
        }
    }

    /// Поставить системную часть (пароль Мака). Если приложение чем-то занято — дождаться.
    func installSystem(needTun: Bool) {
        if busy != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.installSystem(needTun: needTun) }; return }
        connecting("Настраиваю систему…")
        perform("Настраиваю систему…", then: { _ in if self.status.on { self.announce(connect: true) } }) {
            let cmd = "do shell script \"/bin/bash '\(D)/proxy-guard-install.sh' '\(D)/mode'\" with administrator privileges"
            let (rc, _) = sh("/usr/bin/osascript", ["-e", cmd])
            if rc != 0 { return needTun ? "Пароль не введён — VPN работает через прокси" : "Прокси не включён (нет пароля)" }
            if readText("mode") == "on" { setMode(true); Thread.sleep(forTimeInterval: 4) }
            return nil
        }
    }

    /// Окно выбора режима: весь трафик или только прокси.
    func netModeDialog() {
        mascot.hide(fast: true)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = dropIcon()
        a.messageText = "Что пускать через VPN"
        a.informativeText = "Весь трафик — все программы, включая Терминал и игры (служба с правами администратора, пароль Мака один раз).\n\nТолько прокси — браузеры, Telegram и программы, которые слушают системный прокси. Остальные идут напрямую.\n\nСейчас: " + (wantTun() ? "весь трафик." : "только прокси.")
        a.addButton(withTitle: "Весь трафик")
        a.addButton(withTitle: "Только прокси")
        a.addButton(withTitle: "Отмена")
        switch a.runModal() {
        case .alertFirstButtonReturn: switchNet(tun: true)
        case .alertSecondButtonReturn: switchNet(tun: false)
        default: break
        }
    }

    @objc func toggleNetMode() { switchNet(tun: !wantTun()) }

    func switchNet(tun: Bool) {
        guard tun != wantTun() || (tun && !tunUpToDate()) else { return }
        if readText("mode") == "on" { connecting(tun ? "Включаю весь трафик…" : "Переключаю на прокси…") }
        perform(tun ? "Включаю весь трафик…" : "Переключаю на прокси…", then: { _ in
            if self.status.on { self.announce(connect: true) }
            if tun { self.ensureSystemProxy() }
        }) { setNetMode(tun: tun); return nil }
    }

    // MARK: Отрисовка

    func render() {
        renderIcon()
        mascot.setModel(panelModel())
        menu.removeAllItems()
        func info(_ t: String, bold: Bool = false) {
            let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
            i.isEnabled = false
            if bold {
                i.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
            }
            menu.addItem(i)
        }
        func act(_ t: String, _ sel: Selector, enabled: Bool = true, to m: NSMenu? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            i.target = self; i.isEnabled = enabled && busy == nil
            (m ?? menu).addItem(i)
            return i
        }

        let used = readText("profile-used")
        let s = status
        if !s.on {
            info("⏸ VPN выключен — интернет напрямую", bold: true)
        } else if let p = s.tunProblem, s.checked, s.exitCode == nil {
            info("⚠️ Весь трафик не включился: " + p, bold: true)
        } else if !s.running && s.checked {
            info("⚠️ Движок VPN не запущен", bold: true)
        } else if let code = s.exitCode {
            info("🟢 Подключено" + (used.isEmpty ? "" : " — " + used), bold: true)
            info("    Вход: " + (s.entry ?? "—") + "   ·   Выход: " + countryName(code))
            if s.aiBlocked { info("    ИИ (Claude, ChatGPT): закрыты в этом профиле") }
            else if let ai = s.aiCode { info("    ИИ (Claude, ChatGPT): " + countryName(ai)) }
            if let p = s.tunProblem { info("    ⚠️ Весь трафик не включился (" + p + ") — пока только прокси") }
        } else if s.checked {
            info("⚠️ Включён, но связи через VPN нет", bold: true)
            info("    Выберите «Авто» или обновите подписку")
        } else {
            info("🟡 VPN включён" + (used.isEmpty ? "" : " — " + used), bold: true)
        }
        if let b = busy { info("⏳ " + b) }
        if let n = note { info("ℹ️ " + n) }

        menu.addItem(.separator())
        _ = act(s.on ? "Выключить VPN" : "Включить VPN", #selector(toggle))

        menu.addItem(.separator())
        info("Куда подключаться:")
        func addProfile(_ p: Profile, to m: NSMenu) {
            let i = NSMenuItem(title: p.remark + "   — " + p.entry, action: #selector(pickProfile(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = p.remark
            i.state = (s.on && p.remark == used) ? .on : .off
            i.isEnabled = busy == nil
            i.indentationLevel = 1
            m.addItem(i)
        }
        if profiles.isEmpty { info("    (список появится после обновления подписки)") }
        profiles.forEach { addProfile($0, to: menu) }

        menu.addItem(.separator())
        _ = act("Свой сервер (IP и пароль)…", #selector(askServerMenu))
        _ = act("Своя ссылка или ключи…", #selector(askLinkMenu))
        _ = act("Обновить подписку", #selector(updateNow))
        _ = act("Проверить связь", #selector(checkNow))
        if let age = subAge() {
            info("    Подписка от " + human(Date().addingTimeInterval(-age)) + ", обновляется сама раз в час")
        }

        menu.addItem(.separator())
        let svc = NSMenu(); svc.autoenablesItems = false
        let tn = act("Весь трафик через VPN", #selector(toggleNetMode), to: svc)
        tn.state = wantTun() ? .on : .off
        _ = act("Перезапустить движок", #selector(restartEngine), to: svc)
        if let ip = s.exitIP { svc.addItem(.separator()); let i = NSMenuItem(title: "Адрес выхода: " + ip, action: nil, keyEquivalent: ""); i.isEnabled = false; svc.addItem(i) }
        let si = NSMenuItem(title: "Служебное", action: nil, keyEquivalent: ""); si.submenu = svc
        menu.addItem(si)
        let q = act("Выйти из VPN Бюро", #selector(quit))
        q.keyEquivalent = "q"; q.keyEquivalentModifierMask = [.command]
        info("    VPN выключится, интернет пойдёт напрямую")
        _ = act("Проверить обновления", #selector(checkAppUpdate))
        let au = act("Обновляться само", #selector(toggleAutoUpdate), to: svc)
        au.state = updater.autoUpdate ? .on : .off
        svc.addItem(.separator())
        _ = act("Удалить VPN Бюро…", #selector(uninstallDialog), to: svc)
        info("VPN Бюро " + APP_VERSION)
    }

    func human(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'сегодня' HH:mm" : "d MMM HH:mm"
        return f.string(from: d)
    }

    func renderIcon() {
        guard let b = item.button else { return }
        let s = status
        let acting = busy != nil && busy != "Проверяю связь…"
        let look: IconLook
        if acting { look = .looking }
        else if !s.on { look = .sleep }
        else if !s.checked { look = .looking }
        else if s.exitCode != nil { look = .on }
        else { look = .alarm }
        mascot.setIcon(look)
        b.toolTip = !s.on ? "VPN Бюро — выключен"
            : s.exitCode.map { "VPN Бюро — подключено, выход: " + countryName($0) } ?? "VPN Бюро — нет связи"
    }
}

// Пробный запуск новой сборки перед установкой обновления: загрузилась на этом Маке — отвечает «ok <сборка>».
if env["VB_SELFCHECK"] == "1" { print("ok \(APP_BUILD)"); exit(0) }

// Самопроверка без меню (VB_SELFTEST=1): тем же кодом, что и кнопки, проходит по профилям и печатает выход.
if env["VB_SELFTEST"] == "1" {
    func line(_ name: String, _ s: Status) {
        print("\(name) | режим=\(s.on ? "вкл" : "выкл") движок=\(s.running) вход=\(s.entry ?? "—") выход=\(s.exitCode ?? "нет") \(s.exitIP ?? "") ИИ=\(s.aiBlocked ? "закрыт" : (s.aiCode ?? "—")) профиль=\(readText("profile-used"))")
    }
    let only = env["VB_SELFTEST_ONLY"]
    for p in loadProfiles() where only == nil || p.remark.contains(only!) {
        let msg = switchProfile(p.remark)
        Thread.sleep(forTimeInterval: 2)
        line(p.remark + (msg.map { " [" + $0 + "]" } ?? ""), checkStatus())
    }
    setMode(false); Thread.sleep(forTimeInterval: 2); line("ВЫКЛ", checkStatus())
    let direct = sh("/usr/bin/curl", ["-s", "-m", "10", "-x", HTTP_PROXY, "https://www.cloudflare.com/cdn-cgi/trace"]).1
    print("  выкл: через 10819 идёт напрямую, loc=" + (direct.split(separator: "\n").first { $0.hasPrefix("loc=") }.map { String($0.dropFirst(4)) } ?? "нет"))
    _ = switchProfile(loadProfiles().first { $0.isAuto }?.remark ?? ""); Thread.sleep(forTimeInterval: 2); line("снова Авто", checkStatus())
    exit(0)
}

// Показ анимации без движка (VB_ANIM=папка): кадры ролика, островки по состояниям, значки 1x/2x.
if let dir = env["VB_ANIM"] { _ = NSApplication.shared; renderDemo(dir); exit(0) }

let app = NSApplication.shared
let hub = Hub()
app.delegate = hub
app.setActivationPolicy(.accessory)
app.run()
