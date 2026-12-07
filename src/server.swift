// «Свой сервер»: человек вводит IP и пароль root — приложение само ставит на сервер Xray (VLESS + Reality)
// и подключается. Два сервера — каскад: вход (например, в России) → выход (за границей).
// На сервер уходит скрипт server/server-setup.sh (лежит в приложении), по SSH, паролем.
// Пароль живёт только в памяти: ssh берёт его через SSH_ASKPASS из переменной окружения своего процесса,
// на диск он не пишется. Ключ сервера (отпечаток) запоминается в своём known_hosts.
import AppKit

let SERVER_SCRIPT = (Bundle.main.resourcePath ?? "") + "/server/server-setup.sh"
var KNOWN_HOSTS: String { UPD_DIR + "/known_hosts" }

struct ServerLogin {
    var host: String
    var port = 22
    var password: String
    /// «1.2.3.4», «1.2.3.4:2222», «root@host» — разобрать
    init?(_ text: String, password: String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let at = t.lastIndex(of: "@") { t = String(t[t.index(after: at)...]) }
        if t.isEmpty { return nil }
        if let c = t.lastIndex(of: ":"), t.filter({ $0 == ":" }).count == 1, let p = Int(t[t.index(after: c)...]) {
            port = p; t = String(t[..<c])
        }
        guard t.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil else { return nil }
        host = t
        self.password = password
    }
}

struct ServerResult { let port: String, uuid: String, pbk: String, sid: String, sni: String }

/// Запуск команды с данными на вход (stdin) и окружением.
func shInput(_ path: String, _ args: [String], input: Data?, extraEnv: [String: String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var e = ProcessInfo.processInfo.environment
    for (k, v) in extraEnv { e[k] = v }
    p.environment = e
    let out = Pipe(), inp = Pipe()
    p.standardOutput = out; p.standardError = out; p.standardInput = inp
    do { try p.run() } catch { return (-1, "\(error)") }
    if let d = input { inp.fileHandleForWriting.write(d) }
    try? inp.fileHandleForWriting.close()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// ssh на сервер под root. Пароль — через SSH_ASKPASS (маленький скрипт печатает переменную своего окружения).
/// Для проверки: VB_SSH_KEY (вход ключом), VB_SSH_JUMP (через промежуточный сервер).
func ssh(_ s: ServerLogin, _ command: String, input: Data?) -> (Int32, String) {
    try? FileManager.default.createDirectory(atPath: UPD_DIR, withIntermediateDirectories: true)
    var args = ["-o", "StrictHostKeyChecking=accept-new", "-o", "UserKnownHostsFile=" + KNOWN_HOSTS,
                "-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4",
                "-o", "LogLevel=ERROR", "-o", "ControlMaster=no", "-o", "ControlPath=none", "-p", String(s.port)]
    var envs: [String: String] = [:]
    if let key = env["VB_SSH_KEY"] {
        args += ["-i", key, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes"]
    } else {
        let ask = UPD_DIR + "/askpass.sh"
        FileManager.default.createFile(atPath: ask, contents: "#!/bin/sh\nprintf '%s\\n' \"$VB_SSH_PW\"\n".data(using: .utf8),
                                       attributes: [.posixPermissions: 0o700])
        args += ["-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "PubkeyAuthentication=no",
                 "-o", "NumberOfPasswordPrompts=1"]
        envs = ["SSH_ASKPASS": ask, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0", "VB_SSH_PW": s.password]
    }
    if let j = env["VB_SSH_JUMP"] { args += ["-J", j] }
    args += ["root@" + s.host, command]
    return shInput("/usr/bin/ssh", args, input: input, extraEnv: envs)
}

/// Понятная причина, если ssh не пустил.
func sshProblem(_ out: String, _ s: ServerLogin) -> String? {
    if out.contains("Permission denied") { return "Пароль от сервера \(s.host) не подошёл — проверьте его в письме хостинга" }
    if out.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || out.contains("Host key verification failed") {
        sh("/usr/bin/ssh-keygen", ["-R", s.port == 22 ? s.host : "[\(s.host)]:\(s.port)", "-f", KNOWN_HOSTS])
        return "Сервер \(s.host) представился по-новому (его переустанавливали?). Если да — нажмите ещё раз"
    }
    if out.contains("Connection refused") {
        return s.port == 22 ? "Сервер \(s.host) не пускает. Проверьте адрес. Если хостинг в письме указал для входа ещё и «порт» (число вроде 2222) — допишите его к адресу через двоеточие: \(s.host):2222"
                            : "Сервер \(s.host) не пускает на порт \(s.port) — проверьте адрес и порт в письме хостинга"
    }
    if out.contains("timed out") || out.contains("No route") || out.contains("Could not resolve") || out.contains("Network is unreachable") {
        return "Сервер \(s.host) не отвечает — проверьте адрес и интернет"
    }
    return nil
}

/// Настроить один сервер. step — что показать на капле. Ошибка — текстом.
func setupServer(_ s: ServerLogin, role: String, next: String = "", step: (String) -> Void) -> Result<ServerResult, ServerError> {
    guard let script = FileManager.default.contents(atPath: SERVER_SCRIPT) else { return .failure(ServerError("В приложении нет скрипта сервера")) }
    func q(_ x: String) -> String { "'" + x.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    var cmd = "bash -s -- " + role + (next.isEmpty ? "" : " " + q(next))
    var (rc, out) = ssh(s, cmd, input: script)
    if out.contains("VB_NEED_XRAY"), let from = lastExit {
        // У входа нет доступа к GitHub (бывает в России) — переносим Xray с сервера-выхода через этот Мак.
        step("Переношу Xray на вход…")
        let (r1, bin) = sshData(from, "cat /usr/local/bin/vpnburo-xray")
        if r1 == 0, bin.count > 1_000_000 {
            _ = ssh(s, "cat > /tmp/vpnburo-xray.upload", input: bin)
            cmd = "VB_XRAY_UPLOADED=1 " + cmd
            (rc, out) = ssh(s, cmd, input: script)
        }
    }
    for line in out.split(separator: "\n") where line.hasPrefix("VB_STEP ") { step(String(line.dropFirst("VB_STEP ".count))) }
    if let e = out.split(separator: "\n").first(where: { $0.hasPrefix("VB_ERROR ") }) {
        return .failure(ServerError(s.host + ": " + e.dropFirst("VB_ERROR ".count)))
    }
    if let p = sshProblem(out, s) { return .failure(ServerError(p)) }
    guard rc == 0, let r = out.split(separator: "\n").first(where: { $0.hasPrefix("VB_RESULT ") }) else {
        let tail = out.split(separator: "\n").suffix(2).joined(separator: " ")
        return .failure(ServerError("Не получилось настроить \(s.host)" + (tail.isEmpty ? "" : ": " + tail)))
    }
    let f = r.split(separator: " ").map(String.init)   // VB_RESULT ip port uuid pbk sid sni
    guard f.count >= 7 else { return .failure(ServerError("Сервер ответил непонятно")) }
    if role == "exit" { lastExit = s }
    return .success(ServerResult(port: f[2], uuid: f[3], pbk: f[4], sid: f[5], sni: f[6]))
}
var lastExit: ServerLogin? = nil

struct ServerError: Error { let text: String; init(_ t: String) { text = t } }

/// Двоичные данные с сервера (для переноса Xray): ssh сливает вывод и ошибки в строку, поэтому — через base64.
func sshData(_ s: ServerLogin, _ command: String) -> (Int32, Data) {
    let (rc, out) = ssh(s, command + " | base64 -w0", input: nil)
    guard rc == 0, let d = Data(base64Encoded: out.trimmingCharacters(in: .whitespacesAndNewlines)) else { return (1, Data()) }
    return (0, d)
}

/// Ключ vless:// к настроенному серверу.
func vlessLink(host: String, _ r: ServerResult, name: String) -> String {
    var h = host, p = r.port
    // Проверка через туннель: VB_TEST_MAP="адрес:порт=127.0.0.1:порт,…"
    for m in (env["VB_TEST_MAP"] ?? "").split(separator: ",") {
        let kv = m.split(separator: "=").map(String.init)
        if kv.count == 2, kv[0] == "\(host):\(r.port)" { let t = kv[1].split(separator: ":"); h = String(t[0]); p = String(t[1]) }
    }
    let n = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "server"
    return "vless://\(r.uuid)@\(h):\(p)?type=tcp&security=reality&encryption=none&flow=xtls-rprx-vision&sni=\(r.sni)&fp=chrome&pbk=\(r.pbk)&sid=\(r.sid)#\(n)"
}

extension Hub {
    /// Окно «Свой сервер»: выход (обязательно) и вход для каскада (необязательно).
    func askServer() {
        guard busy == nil else { return }
        mascot.hide(fast: true)
        NSApp.activate(ignoringOtherApps: true)
        if let t = env["VB_TESTSERVER"], env["VB_SNAPDIALOG"] == nil {   // проверка без окна: «выход|вход»
            let parts = t.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let ex = ServerLogin(parts[0], password: "")
            let en = parts.count > 1 && !parts[1].isEmpty ? ServerLogin(parts[1], password: "") : nil
            if let ex = ex { setupServers(exit: ex, entry: en) }
            return
        }
        let a = NSAlert()
        a.icon = dropIcon()
        a.messageText = "Свой сервер"
        a.informativeText = "Впишите адрес и пароль сервера — их присылает хостинг после покупки (сервер на Ubuntu или Debian). Приложение само всё на нём настроит и подключится.\n\nЕсли есть второй сервер в России, впишите и его: подключение пойдёт через него — так меньше тормозит. Нет второго — оставьте нижние поля пустыми.\n\nПароль нужен один раз и нигде не сохраняется."
        let W: CGFloat = 380
        let v = NSView(frame: NSRect(x: 0, y: 0, width: W, height: 172))
        func label(_ t: String, _ y: CGFloat, bold: Bool = false) {
            let l = NSTextField(labelWithString: t)
            l.font = bold ? .boldSystemFont(ofSize: 12) : .systemFont(ofSize: 11)
            l.textColor = bold ? .labelColor : .secondaryLabelColor
            l.frame = NSRect(x: 0, y: y, width: W, height: 16); v.addSubview(l)
        }
        func field(_ y: CGFloat, _ ph: String, secure: Bool = false) -> NSTextField {
            let f: NSTextField = secure ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
            f.placeholderString = ph
            f.frame = NSRect(x: 0, y: y, width: W, height: 24); v.addSubview(f); return f
        }
        label("Сервер за границей", 154, bold: true)
        let exHost = field(126, "адрес (IP), например 203.0.113.10")
        let exPass = field(96, "пароль от сервера", secure: true)
        label("Сервер в России — необязательно", 64, bold: true)
        let enHost = field(36, "адрес (IP)")
        let enPass = field(6, "пароль от сервера", secure: true)
        exHost.nextKeyView = exPass; exPass.nextKeyView = enHost; enHost.nextKeyView = enPass
        a.accessoryView = v
        a.addButton(withTitle: "Настроить и подключить")
        a.addButton(withTitle: "Отмена")
        a.window.initialFirstResponder = exHost
        if let dir = env["VB_SNAPDIALOG"] {   // проверка: картинка окна без показа
            a.layout(); a.window.center(); a.window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let img = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(a.window.windowNumber), [.boundsIgnoreFraming, .bestResolution]) {
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/свой-сервер.png"))
                }
                exit(0)
            }
            return
        }
        guard a.runModal() == .alertFirstButtonReturn else { return }
        guard let ex = ServerLogin(exHost.stringValue, password: exPass.stringValue), !ex.password.isEmpty else {
            tell("⚠️ Нужны адрес и пароль сервера", "Их присылает хостинг после покупки сервера, обычно в письме."); return
        }
        var en: ServerLogin? = nil
        if !enHost.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let e = ServerLogin(enHost.stringValue, password: enPass.stringValue), !e.password.isEmpty else {
                tell("⚠️ Для каскада нужны адрес и пароль второго сервера", "Или оставьте эти поля пустыми."); return
            }
            en = e
        }
        setupServers(exit: ex, entry: en)
    }

    func setupServers(exit ex: ServerLogin, entry en: ServerLogin?) {
        connecting("Настраиваю сервер…", ex.host)
        let show: (String) -> Void = { t in
            DispatchQueue.main.async {
                self.busy = t; self.render()
                self.mascot.show(Card(kind: .connecting, title: t, sub: en == nil ? ex.host : "\(en!.host) → \(ex.host)"), hold: nil)
            }
        }
        perform("Настраиваю сервер…", then: { msg in
            if let m = msg { self.tell(m, "Если сервер свежий и пароль верный — попробуйте ещё раз через минуту.") }
            else { self.announce(connect: true); self.ensureSystemProxy() }
            if env["VB_TESTSERVER"] != nil {
                print("[сервер] " + (msg ?? "ok, профиль: " + readText("profile-used")) + " | выход: " + (self.status.exitCode ?? "нет") + " | " + (self.status.exitIP ?? ""))
                exit(0)
            }
        }) {
            show(en == nil ? "Настраиваю сервер…" : "Настраиваю выход…")
            let r1 = setupServer(ex, role: "exit") { show($0) }
            guard case .success(let x) = r1 else { if case .failure(let e) = r1 { return "⚠️ " + e.text }; return "⚠️" }
            var lines = [vlessLink(host: ex.host, x, name: en == nil ? "Мой сервер" : "Выход напрямую")]
            var prefer = "Мой сервер"
            if let en = en {
                show("Настраиваю вход…")
                let next = "\(ex.host) \(x.port) \(x.uuid) \(x.pbk) \(x.sid) \(x.sni)"
                let r2 = setupServer(en, role: "entry", next: env["VB_TEST_NEXT"] ?? next) { show($0) }
                guard case .success(let y) = r2 else { if case .failure(let e) = r2 { return "⚠️ Выход готов, а вход нет: " + e.text }; return "⚠️" }
                lines.insert(vlessLink(host: en.host, y, name: "Каскад"), at: 0)
                prefer = "Каскад"
            }
            show("Подключаю…")
            // Свои серверы добавляются к тому, что уже было; прежние ключи к этим же адресам заменяются.
            let hosts = [ex.host] + (en.map { [$0.host] } ?? [])
            let keep = linkLines(readText("sub-url.txt")).filter { l in !hosts.contains { l.contains("@\($0):") } }
            return self.applyLinksNow(lines + keep, prefer: prefer)
        }
    }
}
