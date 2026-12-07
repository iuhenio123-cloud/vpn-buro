// Установка и свои серверы: человек ставит приложение сам (без Терминала) и подключает СВОЙ сервер —
// по IP и паролю (server.swift) или ссылкой на подписку / ключами vless://, trojan://, ss://, vmess://, hysteria2://.
// Ключи в настройки Xray переводит движок (engine/update.sh) — так подписка обновляется раз в час
// и без приложения. Ссылка хранится только на этом Маке: ~/.vpn-buro/sub-url.txt (600).
// Приложение никуда её не отправляет; из интернета оно само скачивает только свои обновления (GitHub Releases).
// Движок лежит в самом приложении (Contents/Resources/engine) и при первом запуске копируется в ~/.vpn-buro.
import AppKit

let LINK_SCHEMES = ["https://", "http://", "vless://", "vmess://", "trojan://", "ss://", "hysteria2://", "hy2://"]
let BUNDLED_ENGINE = (Bundle.main.resourcePath ?? "") + "/engine"
let ENGINE_SET = ["xray", "geoip.dat", "geosite.dat", "update.sh", "proxy-guard-install.sh", "tun-helper.sh"]
/// Режим проверки (подставная папка движка): не трогаем автозапуск приложения, его место и сторожа прокси.
let TEST_RUN = env["VB_D"] != nil

/// Из вставленного текста — только ссылки и ключи (по одному на строку; лишние слова отбрасываются).
func linkLines(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.components(separatedBy: .whitespacesAndNewlines).compactMap { w in
        let t = w.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>«»,;"))
        guard LINK_SCHEMES.contains(where: { t.lowercased().hasPrefix($0) }), t.count > 12, !seen.contains(t) else { return nil }
        seen.insert(t); return t
    }
}

func hasSubscription() -> Bool { !readText("sub-url.txt").isEmpty }

/// Файл с секретами: читать может только эта учётная запись.
func writeSecret(_ name: String, _ text: String) {
    FileManager.default.createFile(atPath: D + "/" + name, contents: (text + "\n").data(using: .utf8),
                                   attributes: [.posixPermissions: 0o600])
}

func writePlist(_ path: String, _ dict: [String: Any]) -> Bool {
    guard let d = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return false }
    return FileManager.default.createFile(atPath: path, contents: d, attributes: [.posixPermissions: 0o644])
}

func hasBundledEngine() -> Bool { FileManager.default.fileExists(atPath: BUNDLED_ENGINE + "/xray") }

let UPDATE_LABEL = LABEL + "-update"
var UPDATE_PLIST: String { (ENGINE_PLIST as NSString).deletingLastPathComponent + "/\(UPDATE_LABEL).plist" }
let HUB_PLIST = NSHomeDirectory() + "/Library/LaunchAgents/app.vpnburo.hub.plist"

/// Первый запуск: движок из приложения → ~/.vpn-buro, две фоновые службы
/// (движок и почасовое обновление подписки). VPN пока выключен — сначала нужна ссылка. nil — получилось.
func installEngineFromBundle() -> String? {
    let fm = FileManager.default
    try? fm.createDirectory(atPath: D, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    for f in ENGINE_SET {
        let dst = D + "/" + f
        try? fm.removeItem(atPath: dst)
        do { try fm.copyItem(atPath: BUNDLED_ENGINE + "/" + f, toPath: dst) } catch { return "не скопировался \(f)" }
        try? fm.setAttributes([.posixPermissions: f == "xray" || f.hasSuffix(".sh") ? 0o755 : 0o644], ofItemAtPath: dst)
    }
    sh("/usr/bin/xattr", ["-cr", D])   // метка «скачано из интернета» досталась бы от архива — движку она мешает
    guard sh(D + "/xray", ["version"]).0 == 0 else {
        return "движок не запускается на этом Маке"
    }
    // Режим «выключен»: движок пускает всё напрямую (прокси тогда не мешает интернету).
    let off = """
    {"log":{"loglevel":"none"},
     "inbounds":[{"tag":"socks","port":10818,"listen":"127.0.0.1","protocol":"socks","settings":{"udp":true,"auth":"noauth"}},
                 {"tag":"http","port":10819,"listen":"127.0.0.1","protocol":"http","settings":{}}],
     "outbounds":[{"tag":"direct","protocol":"freedom"}]}
    """
    try? off.write(toFile: D + "/config-off.json", atomically: true, encoding: .utf8)
    if readText("mode").isEmpty || !fm.fileExists(atPath: D + "/config-on.json") {
        writeText("mode", "off")
        try? fm.removeItem(atPath: D + "/config.json")
        try? fm.createSymbolicLink(atPath: D + "/config.json", withDestinationPath: D + "/config-off.json")
    }
    try? fm.createDirectory(atPath: (ENGINE_PLIST as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    let envs = ["XRAY_LOCATION_ASSET": D, "VB_D": D, "VB_LABEL": LABEL]
    guard writePlist(ENGINE_PLIST, [
        "Label": LABEL, "ProgramArguments": [D + "/xray", "run", "-c", D + "/config.json"],
        "EnvironmentVariables": envs, "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 5,
        "StandardOutPath": D + "/xray.log", "StandardErrorPath": D + "/xray.log"]),
          writePlist(UPDATE_PLIST, [
        "Label": UPDATE_LABEL, "ProgramArguments": ["/bin/bash", D + "/update.sh"],
        "EnvironmentVariables": envs, "StartInterval": 3600, "RunAtLoad": true,
        "StandardOutPath": D + "/update.log", "StandardErrorPath": D + "/update.log"]) else { return "не записались службы" }
    for (l, p) in [(LABEL, ENGINE_PLIST), (UPDATE_LABEL, UPDATE_PLIST)] {
        sh("/bin/launchctl", ["bootout", "gui/\(getuid())/\(l)"])
        sh("/bin/launchctl", ["bootstrap", "gui/\(getuid())", p])
    }
    return nil
}

func bundleBuild(_ app: String) -> Int {
    let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
    return Int((info?["CFBundleVersion"] as? String) ?? "") ?? 0
}

/// Приложение живёт в «Программах» и запускается при входе. Если его открыли из «Загрузок» —
/// копирует себя в ~/Applications и перезапускается оттуда. true — эта копия должна закрыться.
func ensureAppHome() -> Bool {
    if TEST_RUN { return false }
    let fm = FileManager.default
    let home = NSHomeDirectory()
    let cur = Bundle.main.bundlePath
    var target = cur
    if !(cur.hasPrefix("/Applications/") || cur.hasPrefix(home + "/Applications/")) {
        let dst = home + "/Applications/VPN Бюро.app"
        let sys = "/Applications/VPN Бюро.app"
        if fm.fileExists(atPath: sys) && bundleBuild(sys) >= APP_BUILD { target = sys }
        else if fm.fileExists(atPath: dst) && bundleBuild(dst) >= APP_BUILD { target = dst }
        else {
            try? fm.createDirectory(atPath: home + "/Applications", withIntermediateDirectories: true)
            try? fm.removeItem(atPath: dst)
            guard sh("/usr/bin/ditto", [cur, dst]).0 == 0 else { return false }
            sh("/usr/bin/xattr", ["-cr", dst])
            guard sh("/usr/bin/codesign", ["--verify", "--strict", dst]).0 == 0 else { try? fm.removeItem(atPath: dst); return false }
            target = dst
        }
    }
    let exe = target + "/Contents/MacOS/VPN-Buro"
    let old = NSDictionary(contentsOfFile: HUB_PLIST)
    let same = ((old?["ProgramArguments"] as? [String])?.first) == exe
    if !same {
        try? fm.createDirectory(atPath: home + "/Library/LaunchAgents", withIntermediateDirectories: true)
        _ = writePlist(HUB_PLIST, ["Label": "app.vpnburo.hub", "ProgramArguments": [exe], "RunAtLoad": true,
                                   "KeepAlive": ["SuccessfulExit": false], "ProcessType": "Interactive"])
    }
    if target == cur { return false }
    // Запуск уже из «Программ» — через launchd, когда эта копия закроется.
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "sleep 1; launchctl bootout gui/$(id -u)/app.vpnburo.hub 2>/dev/null; launchctl bootstrap gui/$(id -u) \"$0\" || open \"$1\"",
                   HUB_PLIST, target]
    try? p.run()
    return true
}

/// Убрать всё: прокси Мака вернуть как было, сторожа, службы, папку движка, приложение.
/// Пароль Мака спрашивается один раз (для сторожа и системного прокси).
func uninstallEverything() -> String? {
    let guardScript = """
    networksetup -listallnetworkservices | tail -n +2 | grep -v '^\\*' | while IFS= read -r s; do
      [ -z "$s" ] && continue
      if networksetup -getwebproxy "$s" | grep -q '^Port: 10819'; then
        networksetup -setwebproxystate "$s" off; networksetup -setsecurewebproxystate "$s" off; networksetup -setsocksfirewallproxystate "$s" off
      fi
    done
    launchctl bootout system/app.vpnburo.tun 2>/dev/null   # служба сама вернёт DNS и уберёт маршруты
    [ -f '/Library/Application Support/VPN-Buro/tun-helper.sh' ] && /bin/bash '/Library/Application Support/VPN-Buro/tun-helper.sh' dns-restore
    rm -f /Library/LaunchDaemons/app.vpnburo.tun.plist
    launchctl bootout system/app.vpnburo.proxy-guard 2>/dev/null
    rm -f /Library/LaunchDaemons/app.vpnburo.proxy-guard.plist
    rm -rf '/Library/Application Support/VPN-Buro'
    exit 0
    """
    let tmp = NSTemporaryDirectory() + "vpnburo-uninstall-\(getpid()).sh"
    try? guardScript.write(toFile: tmp, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: tmp) }
    let needAdmin = FileManager.default.fileExists(atPath: GUARD_PLIST) || FileManager.default.fileExists(atPath: TUN_PLIST) || proxyPointsToUs()
    if needAdmin && !TEST_RUN {
        let cmd = "do shell script \"/bin/bash '\(tmp)'\" with administrator privileges"
        if sh("/usr/bin/osascript", ["-e", cmd]).0 != 0 { return "Без пароля Мака удалить нельзя: прокси остался бы включённым и пропал бы интернет" }
    }
    for l in [LABEL, UPDATE_LABEL] { sh("/bin/launchctl", ["bootout", "gui/\(getuid())/\(l)"]) }
    let fm = FileManager.default
    for p in [ENGINE_PLIST, UPDATE_PLIST, D, UPD_DIR] { try? fm.removeItem(atPath: p) }
    if !TEST_RUN {
        try? fm.removeItem(atPath: HUB_PLIST)
        try? fm.removeItem(atPath: Bundle.main.bundlePath)
    }
    return nil
}

/// Капля для окон-вопросов (у приложения нет своей иконки — без неё macOS рисует пустую заготовку).
func dropIcon() -> NSImage {
    NSImage(size: NSSize(width: 64, height: 64), flipped: false) { _ in
        drawColorMascot(cx: 32, bottom: 6, w: 36, pose: Pose(), color: C_GREEN); return true
    }
}

/// Сочетания ⌘V, ⌘C, ⌘A, ⌘Z в полях ввода: у приложения без меню их иначе не будет.
func installEditMenu() {
    let main = NSMenu()
    let edit = NSMenu(title: "Правка")
    for (t, s, k) in [("Отменить", "undo:", "z"), ("Вырезать", "cut:", "x"), ("Скопировать", "copy:", "c"),
                      ("Вставить", "paste:", "v"), ("Выбрать всё", "selectAll:", "a")] {
        edit.addItem(NSMenuItem(title: t, action: Selector(s), keyEquivalent: k))
    }
    let ei = NSMenuItem(title: "Правка", action: nil, keyEquivalent: "")
    ei.submenu = edit
    main.addItem(ei)
    NSApp.mainMenu = main
}

/// Название протокола для строки профиля: «VLESS Reality», «Trojan», «Shadowsocks»…
func protoLabel(_ o: [String: Any]) -> String {
    let p = (o["protocol"] as? String) ?? ""
    let sec = ((o["streamSettings"] as? [String: Any])?["security"] as? String) ?? ""
    switch p {
    case "vless": return sec == "reality" ? "VLESS Reality" : (sec == "tls" ? "VLESS TLS" : "VLESS")
    case "vmess": return "VMess"
    case "trojan": return "Trojan"
    case "shadowsocks": return "Shadowsocks"
    case "hysteria": return "Hysteria 2"
    default: return p
    }
}

/// Имя сервера по адресу — из профилей подписки (для «Авто»: какой из серверов выбран).
func remarkFor(address: String) -> String? {
    guard let arr = readJSON("sub.json") as? [[String: Any]] else { return nil }
    for c in arr {
        let bal = ((c["routing"] as? [String: Any])?["balancers"] as? [Any]) ?? []
        guard bal.isEmpty, let r = c["remarks"] as? String else { continue }
        let obs = (c["outbounds"] as? [[String: Any]]) ?? []
        if obs.contains(where: { ($0["tag"] as? String) == "proxy" && proxyAddress($0) == address }) { return r }
    }
    return nil
}

extension Hub {
    /// Окно «вставьте ссылку»: подписка или ключи, по одному в строке. Подставляет из буфера обмена, если там ссылка.
    func askLink() {
        guard busy == nil else { return }
        mascot.hide(fast: true)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = dropIcon()
        a.messageText = hasSubscription() ? "Своя ссылка или ключи" : "Куда подключаться?"
        a.informativeText = "Вставьте ссылку на подписку (https://…) или ключи vless://, trojan://, ss://, vmess://, hysteria2:// — по одному в строке. Их выдаёт ваш сервер или панель, где вы его купили.\n\nСсылка хранится только на этом Маке и никуда не отправляется."
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 396, height: 120))
        tv.isRichText = false
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.autoresizingMask = [.width]
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        sv.documentView = tv
        let clip = linkLines(NSPasteboard.general.string(forType: .string) ?? "")
        tv.string = (clip.isEmpty ? linkLines(readText("sub-url.txt")) : clip).joined(separator: "\n")
        a.accessoryView = sv
        a.addButton(withTitle: "Подключить")
        a.addButton(withTitle: "Отмена")
        a.window.initialFirstResponder = tv
        if let t = env["VB_TESTLINK"] { tv.string = t; applyLinks(linkLines(t)); return }   // проверка без окна
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let lines = linkLines(tv.string)
        guard !lines.isEmpty else {
            tell("⚠️ Не нашёл ни ссылки, ни ключа", "Ссылка начинается с https://, ключ — с vless://, trojan://, ss://, vmess:// или hysteria2://.")
            return
        }
        applyLinks(lines)
    }

    /// Сохранить ссылку, скачать и разобрать; не вышло — вернуть прежнюю и сказать почему.
    func applyLinks(_ lines: [String]) {
        connecting("Проверяю ссылку…", lines.count == 1 ? nil : "\(lines.count) строк")
        perform("Проверяю ссылку…", then: { msg in
            if let m = msg { self.tell(m, "Прежние настройки не тронуты.") }
            else { self.announce(connect: true); self.ensureSystemProxy() }
            if env["VB_TESTLINK"] != nil {
                print("[ссылка] " + (msg ?? "ok, профиль: " + readText("profile-used")) + " | выход: " + (self.status.exitCode ?? "нет") + " | вход: " + (self.status.entry ?? "—"))
                if env["VB_SNAPPANEL"] == nil { exit(0) }
            }
        }) { self.applyLinksNow(lines, prefer: nil) }
    }

    /// То же без окна и очереди (из другой фоновой работы). prefer — какой профиль включить.
    func applyLinksNow(_ lines: [String], prefer: String?) -> String? {
            let prev = readText("sub-url.txt")
            writeSecret("sub-url.txt", lines.joined(separator: "\n"))
            if let p = prefer { writeText("profile", p) } else { try? FileManager.default.removeItem(atPath: D + "/profile") }
            let out = runUpdate(["--no-restart"])
            if out.contains("настройки обновлены") || out.contains("без изменений") {
                setMode(true)
                Thread.sleep(forTimeInterval: 3)
                return nil
            }
            if prev.isEmpty { try? FileManager.default.removeItem(atPath: D + "/sub-url.txt") } else { writeSecret("sub-url.txt", prev) }
            let skipped = out.split(separator: "\n").filter { $0.contains("пропускаю ключ:") }
                .map { $0.replacingOccurrences(of: "  пропускаю ключ: ", with: "") }
            var why = "⚠️ Не подключилось"
            if out.contains("подписка не скачалась") { why = "⚠️ Ссылка не открылась — проверьте её и интернет" }
            else if out.contains("не прошли проверку") { why = "⚠️ Движок не принял эти настройки" }
            else if !skipped.isEmpty { why = "⚠️ Ключ не подошёл: " + skipped.prefix(2).joined(separator: "; ") }
            else if out.contains("не разобрал") { why = "⚠️ По ссылке пришло что-то непонятное" }
            return why
    }

    /// Нижняя строка окна: проверить сейчас или включить/выключить автообновление.
    func updatesDialog() {
        mascot.hide(fast: true)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = dropIcon()
        a.messageText = "Обновления VPN Бюро"
        a.informativeText = "Сейчас стоит версия \(APP_VERSION).\n" + (updater.autoUpdate
            ? "Новые версии ставятся сами: проверка раз в 6 часов, VPN при этом не прерывается."
            : "Автообновление выключено — новые версии ставятся только по кнопке «Проверить сейчас».")
        a.addButton(withTitle: "Проверить сейчас")
        a.addButton(withTitle: updater.autoUpdate ? "Выключить автообновление" : "Включить автообновление")
        a.addButton(withTitle: "Закрыть")
        switch a.runModal() {
        case .alertFirstButtonReturn: checkAppUpdate(); mascot.expand()
        case .alertSecondButtonReturn: updater.autoUpdate.toggle(); render()
        default: break
        }
    }

    /// Спросить ссылку, когда приложение освободится (на старте ещё идёт «Запускаю VPN…»).
    func askLinkWhenIdle(after d: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + d) {
            guard !hasSubscription(), env["VB_SNAPPANEL"] == nil else { return }
            if self.busy != nil { self.askLinkWhenIdle(after: 1); return }
            if env["VB_TESTSERVER"] != nil { self.askServer(); return }
            // Открыть окно-каплю: там на выбор «Свой сервер» и «Вставить ссылку».
            if env["VB_TESTLINK"] == nil { self.mascot.expand(); return }
            self.askLink()
        }
    }

    @objc func toggleAutoUpdate() { updater.autoUpdate.toggle(); render() }
    @objc func askLinkMenu() { askLink() }
    @objc func askServerMenu() { askServer() }

    @objc func uninstallDialog() {
        mascot.hide(fast: true)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = dropIcon()
        a.messageText = "Удалить VPN Бюро?"
        a.informativeText = "Уберу приложение, движок, ссылку на подписку, сторожа прокси и службу «весь трафик» — интернет пойдёт напрямую, как было до установки. macOS может спросить пароль от Мака."
        a.addButton(withTitle: "Удалить")
        a.addButton(withTitle: "Отмена")
        if env["VB_TESTUNINSTALL"] == nil { guard a.runModal() == .alertFirstButtonReturn else { return } }
        guard busy == nil else { return }
        busy = "Удаляю…"; render()
        work.async {
            let err = uninstallEverything()
            DispatchQueue.main.async {
                if let e = err { self.busy = nil; self.note = e; self.render(); self.tell("⚠️ Не удалено", e); return }
                if env["VB_TESTUNINSTALL"] != nil { print("[удаление] готово") }
                NSApp.terminate(nil)
            }
        }
    }
}
