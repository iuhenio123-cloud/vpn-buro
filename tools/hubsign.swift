// Подпись обновлений «VPN Бюро» (Ed25519, CryptoKit).
// Закрытый ключ лежит у того, кто выпускает версии: ~/.config/vpn-buro-public/signing.key (600)
// или по пути из HUBSIGN_KEY. На экран он не выводится.
// Открытый ключ вшит в приложение (src/updatekey.swift) — приложение ставит только то, что подписано этим ключом.
//   hubsign keygen            — создать ключ (один раз), напечатать открытый
//   hubsign pub               — напечатать открытый ключ
//   hubsign sign <файл>       — подпись файла (base64) в stdout
//   hubsign verify <pub> <файл> <подпись-base64>
import CryptoKit
import Foundation

let keyPath = ProcessInfo.processInfo.environment["HUBSIGN_KEY"] ?? (NSHomeDirectory() + "/.config/vpn-buro-public/signing.key")
let keyDir = (keyPath as NSString).deletingLastPathComponent

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let s = try? String(contentsOfFile: keyPath, encoding: .utf8),
          let d = Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines)),
          let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: d) else { fail("нет ключа: \(keyPath) (hubsign keygen)") }
    return k
}

let a = CommandLine.arguments
guard a.count >= 2 else { fail("hubsign keygen | pub | sign <файл> | verify <pub> <файл> <подпись>") }
switch a[1] {
case "keygen":
    if FileManager.default.fileExists(atPath: keyPath) { fail("ключ уже есть: \(keyPath) — не перезаписываю") }
    try? FileManager.default.createDirectory(atPath: keyDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let k = Curve25519.Signing.PrivateKey()
    FileManager.default.createFile(atPath: keyPath, contents: (k.rawRepresentation.base64EncodedString() + "\n").data(using: .utf8),
                                   attributes: [.posixPermissions: 0o600])
    print(k.publicKey.rawRepresentation.base64EncodedString())
case "pub":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard a.count == 3, let d = FileManager.default.contents(atPath: a[2]) else { fail("sign <файл>") }
    guard let sig = try? loadKey().signature(for: d) else { fail("не подписалось") }
    print(sig.base64EncodedString())
case "verify":
    guard a.count == 5, let pd = Data(base64Encoded: a[2]), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pd),
          let d = FileManager.default.contents(atPath: a[3]), let sig = Data(base64Encoded: a[4]) else { fail("verify <pub> <файл> <подпись>") }
    if pub.isValidSignature(sig, for: d) { print("подпись верна") } else { fail("ПОДПИСЬ НЕ СХОДИТСЯ") }
default:
    fail("неизвестная команда")
}
