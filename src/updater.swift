// Самообновление «VPN Бюро» из GitHub Releases (см. publish.sh).
//
// В каждом релизе: zip приложения, файлы движка и latest.json, подписанный ключом Ed25519
// (latest.json.sig). Приложение раз в 6 часов (и через 2 минуты после запуска):
//   1. качает latest.json + подпись, проверяет подпись вшитым открытым ключом — чужое не ставит;
//   2. файлы движка (update.sh, xray, geo*.dat), если отличаются: сверка sha256, xray проверяется
//      на текущих настройках (run -test), старый файл — в ~/.vpn-buro/backup-update/, движок перезапускается;
//   3. приложение, если номер сборки больше: sha256, распаковка, подпись codesign, пробный запуск
//      (VB_SELFCHECK=1 — новая сборка должна ответить «ok»), и только потом замена.
// Замена — когда никто не пользуется окном и ничего не делается: прежняя версия уходит в
// ~/Library/Caches/app.vpnburo.hub/previous.app, новая встаёт на её место, приложение перезапускается
// (под launchd — выходом с ошибкой, иначе через open). VPN при этом не прерывается.
// Автообновление можно выключить (окно → нижняя строка «Обновления…»).
import AppKit
import CryptoKit

let APP_BUILD = Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "") ?? 0
/// Откуда брать обновления: последний релиз на GitHub.
let UPDATE_BASE: String = {
    let u = env["VB_UPDATE_URL"] ?? "https://github.com/iuhenio123-cloud/vpn-buro/releases/latest/download/"
    return u.hasSuffix("/") ? u : u + "/"
}()
let UPD_DIR = env["VB_UPD_DIR"] ?? (NSHomeDirectory() + "/Library/Caches/app.vpnburo.hub")
let ENGINE_FILES: Set<String> = ["update.sh", "xray", "geoip.dat", "geosite.dat", "tun-helper.sh"]

func sha256File(_ path: String) -> String? {
    guard let d = FileManager.default.contents(atPath: path) else { return nil }
    return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
}

struct Manifest {
    struct File { let name: String; let url: String; let sha256: String }
    let version: String
    let build: Int
    let appURL: String
    let appSHA: String
    let notes: String
    let engine: [File]
}

final class Updater {
    let q = DispatchQueue(label: "app.vpnburo.hub.update")
    let work: DispatchQueue            // движок трогаем в той же очереди, что и кнопки приложения
    var running = false
    var lastCheck: Date? = nil
    var ready: (version: String, app: String)? = nil   // проверенная новая версия, ждёт удобного момента
    /// Ставить новые версии самому (по умолчанию да). Выключатель — файл auto-off рядом с журналом обновлений.
    var autoUpdate: Bool {
        get { !FileManager.default.fileExists(atPath: UPD_DIR + "/auto-off") }
        set {
            if newValue { try? FileManager.default.removeItem(atPath: UPD_DIR + "/auto-off") }
            else { FileManager.default.createFile(atPath: UPD_DIR + "/auto-off", contents: Data()) }
            log(newValue ? "автообновление включено" : "автообновление выключено")
        }
    }

    init(work: DispatchQueue) {
        self.work = work
        try? FileManager.default.createDirectory(atPath: UPD_DIR, withIntermediateDirectories: true)
    }

    func log(_ s: String) {
        let p = UPD_DIR + "/updater.log"
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        lines.append(f.string(from: Date()) + "  " + s)
        if lines.count > 120 { lines = Array(lines.suffix(80)) }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: p, atomically: true, encoding: .utf8)
        if env["VB_UPD_VERBOSE"] != nil { print("[обновление] " + s) }
    }

    /// Скачать: напрямую; при неудаче — с адресом от публичного DNS (как update.sh); потом через свой VPN.
    func fetch(_ url: String, to out: String) -> Bool {
        try? FileManager.default.removeItem(atPath: out)
        let base = ["-sfL", "-m", "180", "-A", "VPN-Buro/\(APP_VERSION)", "-o", out]
        if sh("/usr/bin/curl", base + ["--noproxy", "*", url]).0 == 0 { return true }
        if let host = URL(string: url)?.host {
            let ip = sh("/usr/bin/dig", ["+short", "+time=3", "+tries=1", "A", host, "@77.88.8.8"]).1
                .split(separator: "\n").map(String.init).last { $0.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil }
            if let ip = ip, sh("/usr/bin/curl", base + ["--noproxy", "*", "--resolve", "\(host):443:\(ip)", url]).0 == 0 { return true }
        }
        return sh("/usr/bin/curl", base + ["-x", HTTP_PROXY, url]).0 == 0
    }

    func full(_ u: String) -> String { u.hasPrefix("https://") || u.hasPrefix("http://") ? u : UPDATE_BASE + u }

    func loadManifest() -> (Manifest?, String) {
        let dir = UPD_DIR + "/check"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let mp = dir + "/latest.json", sp = dir + "/latest.json.sig"
        guard fetch(UPDATE_BASE + "latest.json", to: mp), fetch(UPDATE_BASE + "latest.json.sig", to: sp) else {
            return (nil, "сервер обновлений не ответил")
        }
        guard let md = FileManager.default.contents(atPath: mp),
              let sigText = try? String(contentsOfFile: sp, encoding: .utf8),
              let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let pd = Data(base64Encoded: UPDATE_PUBKEY),
              let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pd),
              pub.isValidSignature(sig, for: md) else {
            return (nil, "подпись обновления не сошлась — не ставлю")
        }
        guard let j = try? JSONSerialization.jsonObject(with: md) as? [String: Any],
              let v = j["version"] as? String, let b = j["build"] as? Int,
              let app = j["app"] as? [String: Any], let au = app["url"] as? String, let ah = app["sha256"] as? String else {
            return (nil, "описание обновления не разобрал")
        }
        let eng = ((j["engine"] as? [[String: Any]]) ?? []).compactMap { e -> Manifest.File? in
            guard let n = e["name"] as? String, ENGINE_FILES.contains(n), let u = e["url"] as? String, let h = e["sha256"] as? String else { return nil }
            return Manifest.File(name: n, url: u, sha256: h)
        }
        return (Manifest(version: v, build: b, appURL: au, appSHA: ah, notes: (j["notes"] as? String) ?? "", engine: eng), "")
    }

    /// Проверить (и подготовить). done — на главной очереди, человеческим языком.
    func check(manual: Bool, done: @escaping (String) -> Void) {
        guard !running else { done("Проверка обновлений уже идёт"); return }
        running = true
        q.async {
            let msg = self.run()
            DispatchQueue.main.async {
                self.running = false
                self.lastCheck = Date()
                done(msg)
            }
        }
    }

    private func run() -> String {
        let (mOpt, err) = loadManifest()
        guard let m = mOpt else { log(err); return "Обновления: " + err }
        var parts: [String] = []
        // Движок
        let changed = m.engine.filter { sha256File(D + "/" + $0.name) != $0.sha256 }
        if !changed.isEmpty {
            let r = installEngine(changed)
            parts.append(r)
        }
        // Приложение
        if m.build > APP_BUILD {
            if let ready = ready, ready.version == m.version { return "Новая версия \(m.version) готова — поставлю, когда окно закроется" }
            switch stageApp(m) {
            case .some(let path):
                ready = (m.version, path)
                log("приложение \(m.version) (сборка \(m.build)) готово к установке")
                parts.append("Новая версия \(m.version) скачана и проверена")
            case .none:
                parts.append("Новую версию \(m.version) поставить не вышло (подробности в журнале обновлений)")
            }
        } else {
            log("приложение актуально: \(APP_VERSION) (сборка \(APP_BUILD)), на сервере \(m.build)")
        }
        return parts.isEmpty ? "Стоит последняя версия \(APP_VERSION)" : parts.joined(separator: ". ")
    }

    private func installEngine(_ files: [Manifest.File]) -> String {
        let dir = UPD_DIR + "/engine"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var staged: [(Manifest.File, String)] = []
        for f in files {
            let p = dir + "/" + f.name
            guard fetch(full(f.url), to: p), sha256File(p) == f.sha256 else { log("движок: \(f.name) не скачался или не сошлась сумма"); return "Файлы движка не скачались" }
            if f.name == "xray" {
                chmod(p, 0o755)
                let ok = sh(p, ["version"]).0 == 0 &&
                    sh(p, ["run", "-test", "-c", D + "/config.json"], extraEnv: ["XRAY_LOCATION_ASSET": D]).0 == 0
                guard ok else { log("движок: новый xray не прошёл проверку на текущих настройках — оставил прежний"); return "Новый движок не прошёл проверку — оставил прежний" }
            }
            if f.name == "update.sh" || f.name == "tun-helper.sh" {
                chmod(p, 0o755)
                guard sh("/bin/bash", ["-n", p]).0 == 0 else { log("движок: \(f.name) с ошибкой — не ставлю"); return "\(f.name) пришёл с ошибкой" }
            }
            staged.append((f, p))
        }
        // Замена — в очереди приложения, чтобы не столкнуться с нажатой кнопкой.
        var result = ""
        work.sync {
            let bk = D + "/backup-update"
            try? FileManager.default.createDirectory(atPath: bk, withIntermediateDirectories: true)
            let stamp = { () -> String in let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }()
            var restart = false, rebuild = false
            for (f, p) in staged {
                let dst = D + "/" + f.name
                if FileManager.default.fileExists(atPath: dst) { try? FileManager.default.copyItem(atPath: dst, toPath: bk + "/\(f.name).\(stamp)") }
                _ = sh("/bin/mv", ["-f", p, dst])
                if f.name == "update.sh" { rebuild = true } else if f.name != "tun-helper.sh" { restart = true }
                log("движок: обновлён \(f.name)")
            }
            if rebuild { _ = runUpdate(["--offline"]) }       // пересобрать настройки новым update.sh (он сам перезапустит движок)
            if restart && readText("mode") == "on" { _ = sh("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(LABEL)"]) }
            // старые копии: оставить по 3 на файл
            if let all = try? FileManager.default.contentsOfDirectory(atPath: bk) {
                for n in ENGINE_FILES {
                    let mine = all.filter { $0.hasPrefix(n + ".") }.sorted()
                    for old in mine.dropLast(3) { try? FileManager.default.removeItem(atPath: bk + "/" + old) }
                }
            }
            result = "Движок обновлён: " + staged.map { $0.0.name }.joined(separator: ", ")
        }
        return result
    }

    private func stageApp(_ m: Manifest) -> String? {
        let zip = UPD_DIR + "/app.zip", st = UPD_DIR + "/staged"
        guard fetch(full(m.appURL), to: zip) else { log("приложение: zip не скачался"); return nil }
        guard sha256File(zip) == m.appSHA else { log("приложение: sha256 не сошлась"); return nil }
        try? FileManager.default.removeItem(atPath: st)
        try? FileManager.default.createDirectory(atPath: st, withIntermediateDirectories: true)
        guard sh("/usr/bin/ditto", ["-x", "-k", zip, st]).0 == 0,
              let name = (try? FileManager.default.contentsOfDirectory(atPath: st))?.first(where: { $0.hasSuffix(".app") }) else {
            log("приложение: не распаковалось"); return nil
        }
        let app = st + "/" + name
        _ = sh("/usr/bin/xattr", ["-cr", app])
        let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
        guard info?["CFBundleIdentifier"] as? String == "app.vpnburo.hub",
              Int((info?["CFBundleVersion"] as? String) ?? "") == m.build else { log("приложение: в архиве не та программа или не та сборка"); return nil }
        guard sh("/usr/bin/codesign", ["--verify", "--strict", app]).0 == 0 else { log("приложение: codesign не прошёл"); return nil }
        let exe = app + "/Contents/MacOS/" + ((info?["CFBundleExecutable"] as? String) ?? "VPN-Buro")
        let (rc, out) = sh(exe, [], extraEnv: ["VB_SELFCHECK": "1"])
        guard rc == 0, out.contains("ok \(m.build)") else { log("приложение: новая сборка не запустилась на этом Маке (\(rc)) — не ставлю"); return nil }
        return app
    }

    /// Поставить подготовленную версию и перезапуститься. Возвращает ошибку, если не вышло.
    func installReady() -> String? {
        guard let r = ready else { return nil }
        let cur = Bundle.main.bundlePath
        guard cur.hasSuffix(".app") else { ready = nil; return "запущено не из .app — ставить некуда" }
        let prev = UPD_DIR + "/previous.app"
        let fm = FileManager.default
        try? fm.removeItem(atPath: prev)
        do {
            try fm.moveItem(atPath: cur, toPath: prev)
        } catch {
            log("установка: не убрал прежнюю версию: \(error.localizedDescription)"); ready = nil; return "не смог заменить приложение"
        }
        do {
            try fm.moveItem(atPath: r.app, toPath: cur)
        } catch {
            try? fm.moveItem(atPath: prev, toPath: cur)   // вернуть как было
            log("установка: не поставил новую версию, вернул прежнюю: \(error.localizedDescription)"); ready = nil; return "не смог поставить новую версию"
        }
        try? "\(APP_VERSION)|\(APP_BUILD)".write(toFile: UPD_DIR + "/updated-from", atomically: true, encoding: .utf8)
        log("установлена \(r.version) вместо \(APP_VERSION), перезапуск")
        if env["VB_NO_RELAUNCH"] == "1" { print("[обновление] поставлено \(r.version), перезапуск пропущен (проверка)"); exit(0) }
        if env["XPC_SERVICE_NAME"] == "app.vpnburo.hub" {
            exit(3)   // launchd (KeepAlive SuccessfulExit=false) сам запустит новую версию
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", cur]
        try? p.run()
        exit(0)
    }

    /// Запуск после обновления: с какой версии обновились (один раз; nil — не обновлялись).
    func takeUpdatedFrom() -> String? {
        let p = UPD_DIR + "/updated-from"
        guard let s = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(atPath: p)
        let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|").map(String.init)
        guard let old = parts.first, Int(parts.last ?? "") != APP_BUILD else { return nil }
        return old == APP_VERSION ? "\(old), сборка \(parts.last ?? "")" : old
    }
}
