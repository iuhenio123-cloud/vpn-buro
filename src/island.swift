// Островок под значком: маленькая капля-уведомление и большое окно-капля со всем управлением.
// Рисуется своим кодом (Core Graphics) — без WebKit, чтобы старому MacBook Air было легко.
// Нажатие на значок → капля вытекает из него и раскрывается в окно: большая капля-герой
// (смотрит на курсор, спит, когда VPN выключен), переключатель, «Куда подключаться», подписка,
// проверка, служебное, выход. Клик мимо или по значку — втягивается обратно.
// Классическое меню осталось запасным: правый клик или ⌥-клик по значку.
import AppKit

// MARK: - Цвета и данные

let C_GREEN = NSColor(srgbRed: 0x22 / 255.0, green: 0xc0 / 255.0, blue: 0x6a / 255.0, alpha: 1)
let C_AMBER = NSColor(srgbRed: 0xf2 / 255.0, green: 0xa5 / 255.0, blue: 0x16 / 255.0, alpha: 1)
let C_RED = NSColor(srgbRed: 1, green: 0x4b / 255.0, blue: 0x4f / 255.0, alpha: 1)
let C_GREY = NSColor(srgbRed: 0x8e / 255.0, green: 0x91 / 255.0, blue: 0x96 / 255.0, alpha: 1)
let C_ISLAND = NSColor(srgbRed: 0x0e / 255.0, green: 0x0e / 255.0, blue: 0x10 / 255.0, alpha: 0.97)

enum CardKind { case connecting, connected, off, error }

func kindColor(_ k: CardKind) -> NSColor {
    switch k { case .connecting: return C_AMBER; case .connected: return C_GREEN; case .off: return C_GREY; case .error: return C_RED }
}

struct Card {
    var kind: CardKind = .off
    var title = ""
    var sub = ""
    var color: NSColor { kindColor(kind) }
}

enum PanelAction: Equatable { case toggle, pick(String), spare, update, check, restart, quit, appUpdate, link, server, netMode, none }

struct PanelProfile {
    var remark: String
    var detail: String
    var selected: Bool
}

/// Что показывает окно (собирает приложение из своего состояния).
struct PanelModel {
    var kind: CardKind = .off
    var on = false
    var busy = false
    var checking = false      // идёт только проверка связи: вид прежний, кнопки ждут
    var title = "VPN выключен", sub = "", sub2 = ""
    var note: String? = nil
    var profiles: [PanelProfile] = []
    var subInfo = ""
    var exitIP: String? = nil
    var version = ""
    var needLink = false      // своей ссылки ещё нет — вместо списка кнопки «Свой сервер» и «Вставить»
    var linkRow = false       // строка «Своя ссылка или ключи» в служебной группе
    var serverRow = false     // строка «Свой сервер» (IP и пароль)
    var netRow = ""           // строка «Режим»: «весь трафик» / «только прокси» (пусто — не показывать)
    var footerHover = "Проверить обновления"
}

// MARK: - Разметка окна

let PANEL_W: CGFloat = 348
let ISLAND_W: CGFloat = 420, ISLAND_H: CGFloat = 112
let ISLAND_RISE: CGFloat = 3       // окно заходит на 3 pt в строку меню — «шейка» начинается у значка
let TOP_GAP: CGFloat = 13          // от низа строки меню до тела капли (там шейка)
let SHADOW_PAD: CGFloat = 40

enum RowKind { case profile, spare, action, quit, empty }

struct PRow {
    var rect: NSRect
    var kind: RowKind
    var icon = ""
    var title = ""
    var detail = ""
    var profile: PanelProfile? = nil
    var action: PanelAction = .none
    var enabled = true
    var lastInGroup = false
}

struct PLayout {
    var height: CGFloat = 0
    var hero = NSRect.zero
    var mascotCX: CGFloat = 0, mascotBottom: CGFloat = 0, mascotW: CGFloat = 40
    var switchRect = NSRect.zero
    var note: NSRect? = nil
    var labelTop: CGFloat = 0
    var groups: [NSRect] = []
    var rows: [PRow] = []
    var footerTop: CGFloat = 0
    var footerRect = NSRect.zero
}

/// Разметка от левого верхнего угла тела (x, top). Её же используют рисование и клики.
func panelLayout(_ m: PanelModel, spareOpen: Bool, x bx: CGFloat, top: CGFloat) -> PLayout {
    let pad: CGFloat = 14, iw = PANEL_W - 2 * pad, rh: CGFloat = 36
    var L = PLayout()
    var y: CGFloat = 14
    func r(_ yy: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: bx + pad, y: top - yy - h, width: iw, height: h) }

    let heroH: CGFloat = m.sub2.isEmpty ? 64 : 78
    L.hero = r(y, heroH)
    L.mascotW = 40
    L.mascotCX = bx + pad + 26
    L.mascotBottom = L.hero.midY - L.mascotW * 1.48 / 2 - 2
    L.switchRect = NSRect(x: bx + PANEL_W - pad - 50, y: L.hero.maxY - 8 - 30, width: 50, height: 30)
    y += heroH + 8
    if m.note != nil { L.note = r(y, 30); y += 40 }
    L.labelTop = top - y
    y += 22

    let gTop = y
    if m.profiles.isEmpty && m.needLink {
        if m.serverRow {
            L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "server.rack", title: "Свой сервер", detail: "IP и пароль", action: .server, enabled: !m.busy)); y += rh
        }
        L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "link", title: "Вставить ссылку или ключ", detail: "vless, trojan, ss…", action: .link, enabled: !m.busy)); y += rh
    } else if m.profiles.isEmpty {
        L.rows.append(PRow(rect: r(y, rh), kind: .empty, title: "Список появится после обновления подписки", enabled: false)); y += rh
    }
    for p in m.profiles {
        L.rows.append(PRow(rect: r(y, rh), kind: .profile, title: p.remark, detail: p.detail, profile: p, action: .pick(p.remark), enabled: !m.busy)); y += rh
    }
    L.rows[L.rows.count - 1].lastInGroup = true
    L.groups.append(r(gTop, y - gTop))
    y += 10

    let g2 = y
    if m.linkRow && m.serverRow {
        L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "server.rack", title: "Свой сервер", detail: "IP и пароль", action: .server, enabled: !m.busy)); y += rh
    }
    if m.linkRow {
        L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "link", title: "Своя ссылка или ключи", detail: "", action: .link, enabled: !m.busy)); y += rh
    }
    L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "arrow.clockwise", title: "Обновить подписку", detail: m.subInfo, action: .update, enabled: !m.busy)); y += rh
    if !m.netRow.isEmpty {
        L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "network", title: "Режим", detail: m.netRow, action: .netMode, enabled: !m.busy)); y += rh
    }
    L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "waveform.path.ecg", title: "Проверить связь", detail: m.exitIP ?? "", action: .check, enabled: !m.busy)); y += rh
    L.rows.append(PRow(rect: r(y, rh), kind: .action, icon: "gearshape", title: "Перезапустить движок", detail: "", action: .restart, enabled: !m.busy, lastInGroup: true)); y += rh
    L.groups.append(r(g2, y - g2))
    y += 8

    L.rows.append(PRow(rect: r(y, 46), kind: .quit, icon: "power", title: "Выйти из VPN Бюро", detail: "VPN выключится, интернет пойдёт напрямую", action: .quit, enabled: !m.busy, lastInGroup: true)); y += 46
    y += 4
    L.footerTop = top - y
    L.footerRect = NSRect(x: bx + 60, y: top - y - 18, width: PANEL_W - 120, height: 20)
    y += 16 + 10
    L.height = y
    return L
}

// MARK: - Рисование

func attr(_ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, align: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
    let ps = NSMutableParagraphStyle()
    ps.lineBreakMode = .byTruncatingTail
    ps.alignment = align
    return [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: ps]
}

/// Одна строка текста: верх строки на yTop, обрезается многоточием по ширине.
func drawLine(_ text: String, _ a: [NSAttributedString.Key: Any], x: CGFloat, yTop: CGFloat, width: CGFloat) {
    let f = a[.font] as! NSFont
    let h = ceil(f.ascender - f.descender + f.leading) + 1
    NSAttributedString(string: text, attributes: a).draw(with: NSRect(x: x, y: yTop - h, width: width, height: h),
                                                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
}

func drawSymbol(_ name: String, center: NSPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .medium) {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
          let img = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight)) else { return }
    let s = img.size
    let tinted = NSImage(size: s, flipped: false) { r in
        img.draw(in: r); color.set(); r.fill(using: .sourceAtop); return true
    }
    tinted.draw(in: NSRect(x: round(center.x - s.width / 2), y: round(center.y - s.height / 2), width: s.width, height: s.height))
}

/// «Брум»: вспышка за каплей, кольцо, блик по островку, цветная кромка.
func drawSplash(_ s: Double, bulb: NSPoint, shape: NSBezierPath, body: NSRect, radius: CGFloat, color: NSColor, scale k: CGFloat, ctx: CGContext) {
    guard s >= 0, s < 0.9 else { return }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let path = shape.cgPathCompat
    let p = clamp01(s / 0.7), e = CGFloat(easeOutC(p))
    let c0 = color.withAlphaComponent(0.6 * (1 - CGFloat(p))).cgColor, c1 = color.withAlphaComponent(0).cgColor
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    if let g = CGGradient(colorsSpace: cs, colors: [c0, c1] as CFArray, locations: [0, 1]) {
        ctx.drawRadialGradient(g, startCenter: bulb, startRadius: 0, endCenter: bulb, endRadius: (14 + 40 * e) * k, options: [])
    }
    let rp = clamp01(s / 0.6), re = CGFloat(easeOutC(rp))
    let rr = (12 + 30 * re) * k
    let ring = NSBezierPath(ovalIn: NSRect(x: bulb.x - rr, y: bulb.y - rr, width: 2 * rr, height: 2 * rr))
    ring.lineWidth = 2.2 * (1 - re) + 0.4
    color.withAlphaComponent(0.75 * (1 - CGFloat(rp))).setStroke(); ring.stroke()
    let wp = clamp01((s - 0.08) / 0.55)
    if wp > 0, wp < 1 {
        let bxp = body.minX - 70 + (body.width + 140) * CGFloat(easeInOutC(wp))
        let w0 = NSColor(white: 1, alpha: 0).cgColor, w1 = NSColor(white: 1, alpha: 0.13).cgColor
        if let g = CGGradient(colorsSpace: cs, colors: [w0, w1, w0] as CFArray, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: bxp - 40, y: body.minY), end: CGPoint(x: bxp + 40, y: body.minY + 80), options: [])
        }
    }
    ctx.restoreGState()
    let fp = clamp01(s / 0.6)
    color.withAlphaComponent(0.7 * (1 - CGFloat(fp))).setStroke()
    let edge = NSBezierPath(roundedRect: body.insetBy(dx: 0.75, dy: 0.75), xRadius: radius - 0.7, yRadius: radius - 0.7)
    edge.lineWidth = 1.5; edge.stroke()
}

/// Всё, что нужно, чтобы нарисовать один кадр островка.
struct IslandFrame {
    var anchorX: CGFloat = 200     // середина значка (в координатах окна островка)
    var sx: CGFloat = 1, sy: CGFloat = 1, alpha: CGFloat = 0
    var neck: CGFloat = 0
    var card = Card()
    var pose = Pose()
    var splash: Double? = nil     // секунды с начала «мелька»
    // большое окно
    var expanded = false
    var model = PanelModel()
    var spareOpen = false
    var hover: Int? = nil          // номер строки под курсором; −2 — переключатель
    var knob: CGFloat = 0          // 0 — выкл, 1 — вкл
    var pressed: Int? = nil
}

/// Где тело капли в окне островка.
func islandBody(_ f: IslandFrame, bounds: NSRect) -> (NSRect, PLayout?) {
    let top = bounds.height - TOP_GAP
    if f.expanded {
        let bx = min(max(f.anchorX - PANEL_W / 2, 8), bounds.width - 8 - PANEL_W)
        let L = panelLayout(f.model, spareOpen: f.spareOpen, x: bx, top: top)
        return (NSRect(x: bx, y: top - L.height, width: PANEL_W, height: L.height), L)
    }
    let t = NSAttributedString(string: f.card.title, attributes: attr(13.5, .semibold, .white)).size().width
    let s = NSAttributedString(string: f.card.sub, attributes: attr(12, .regular, .white)).size().width
    let bw = min(max(60 + max(t, s) + 24, 210), bounds.width - 16)
    let bx = min(max(f.anchorX - bw / 2, 8), bounds.width - 8 - bw)
    return (NSRect(x: bx, y: top - 60, width: bw, height: 60), nil)
}

func drawIsland(_ f: IslandFrame, in bounds: NSRect) {
    guard f.alpha > 0.003, let ctx = NSGraphicsContext.current?.cgContext else { return }
    let H = bounds.height
    let (body, layout) = islandBody(f, bounds: bounds)
    let radius: CGFloat = f.expanded ? 26 : 22
    let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    let ax = f.anchorX
    let top = H - TOP_GAP

    ctx.saveGState()
    ctx.setAlpha(f.alpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)

    // Шейка: от значка вниз, с талией, расходится в тело.
    if f.neck > 0.01 {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: f.neck); ctx.translateBy(x: 0, y: -H)
        let y0 = H, y1 = top - 2, mid = top + 5
        let n = NSBezierPath()
        n.move(to: NSPoint(x: ax - 5, y: y0))
        n.curve(to: NSPoint(x: ax - 3, y: mid), controlPoint1: NSPoint(x: ax - 4.2, y: y0 - 3), controlPoint2: NSPoint(x: ax - 3, y: mid + 3))
        n.curve(to: NSPoint(x: ax - 24, y: y1), controlPoint1: NSPoint(x: ax - 3, y: mid - 4), controlPoint2: NSPoint(x: ax - 9, y: y1 + 1))
        n.line(to: NSPoint(x: ax + 24, y: y1))
        n.curve(to: NSPoint(x: ax + 3, y: mid), controlPoint1: NSPoint(x: ax + 9, y: y1 + 1), controlPoint2: NSPoint(x: ax + 3, y: mid - 4))
        n.curve(to: NSPoint(x: ax + 5, y: y0), controlPoint1: NSPoint(x: ax + 3, y: mid + 3), controlPoint2: NSPoint(x: ax + 4.2, y: y0 - 3))
        n.close()
        C_ISLAND.setFill(); n.fill()
        ctx.restoreGState()
    }

    // Тело: масштаб от точки у значка.
    let ox = ax, oy = H + 4
    ctx.translateBy(x: ox, y: oy); ctx.scaleBy(x: f.sx, y: f.sy); ctx.translateBy(x: -ox, y: -oy)

    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor(white: 0, alpha: 0.45); sh.shadowBlurRadius = f.expanded ? 22 : 16; sh.shadowOffset = NSSize(width: 0, height: -6)
    sh.set()
    C_ISLAND.setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 1, alpha: 0.09).setStroke(); shape.lineWidth = 1; shape.stroke()

    if let L = layout {
        drawPanel(f, L, body: body, shape: shape, radius: radius, ctx: ctx)
    } else {
        let mw: CGFloat = 25
        let mcx = body.minX + 31
        let mbottom = body.midY - mw * 1.48 / 2
        let color = f.card.color
        if let s = f.splash {
            drawSplash(s, bulb: NSPoint(x: mcx, y: mbottom + mw * 0.5), shape: shape, body: body, radius: radius, color: color, scale: 1, ctx: ctx)
        }
        drawColorMascot(cx: mcx, bottom: mbottom, w: mw, pose: f.pose, color: color)
        let tx = body.minX + 60
        drawLine(f.card.title, attr(13.5, .semibold, NSColor(white: 1, alpha: 0.96)), x: tx, yTop: body.midY + 18, width: body.maxX - tx - 14)
        drawLine(f.card.sub, attr(12, .regular, NSColor(white: 1, alpha: 0.6)), x: tx, yTop: body.midY - 1, width: body.maxX - tx - 14)
    }

    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func drawPanel(_ f: IslandFrame, _ L: PLayout, body: NSRect, shape: NSBezierPath, radius: CGFloat, ctx: CGContext) {
    let m = f.model
    let color = kindColor(m.kind)
    let bulb = NSPoint(x: L.mascotCX, y: L.mascotBottom + L.mascotW * 0.5)

    // Мягкий цветной свет за героем — настроение состояния.
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    if let g = CGGradient(colorsSpace: cs, colors: [color.withAlphaComponent(0.16).cgColor, color.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
        ctx.saveGState(); ctx.addPath(shape.cgPathCompat); ctx.clip()
        ctx.drawRadialGradient(g, startCenter: bulb, startRadius: 0, endCenter: bulb, endRadius: 120, options: [])
        ctx.restoreGState()
    }
    if let s = f.splash { drawSplash(s, bulb: bulb, shape: shape, body: body, radius: radius, color: color, scale: 1.5, ctx: ctx) }
    drawColorMascot(cx: L.mascotCX, bottom: L.mascotBottom, w: L.mascotW, pose: f.pose, color: color)

    // Текст героя
    let tx = body.minX + 14 + 60
    let tw = L.switchRect.minX - 10 - tx
    let hasSub2 = !m.sub2.isEmpty
    let ty = L.hero.maxY - (hasSub2 ? 8 : 13)
    drawLine(m.title, attr(16, .semibold, NSColor(white: 1, alpha: 0.97)), x: tx, yTop: ty, width: tw)
    drawLine(m.sub, attr(12.5, .regular, NSColor(white: 1, alpha: 0.66)), x: tx, yTop: ty - 22, width: body.maxX - 14 - tx)
    if hasSub2 { drawLine(m.sub2, attr(12, .regular, NSColor(white: 1, alpha: 0.45)), x: tx, yTop: ty - 40, width: body.maxX - 14 - tx) }

    // Переключатель
    let sr = L.switchRect
    let k = f.knob
    let track = NSBezierPath(roundedRect: sr, xRadius: sr.height / 2, yRadius: sr.height / 2)
    let offC = NSColor(white: 1, alpha: 0.16)
    let onC = m.busy && !m.checking ? C_AMBER : C_GREEN
    (offC.blended(withFraction: min(max(k, 0), 1), of: onC) ?? onC).setFill(); track.fill()
    if f.hover == -2 { NSColor(white: 1, alpha: 0.08).setFill(); track.fill() }
    let kd = sr.height - 4
    let kx = sr.minX + 2 + (sr.width - 4 - kd) * k
    NSGraphicsContext.saveGraphicsState()
    let ks = NSShadow(); ks.shadowColor = NSColor(white: 0, alpha: 0.35); ks.shadowBlurRadius = 3; ks.shadowOffset = NSSize(width: 0, height: -1); ks.set()
    NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: kx, y: sr.minY + 2, width: kd, height: kd)).fill()
    NSGraphicsContext.restoreGraphicsState()

    // Итог последнего действия
    if let n = L.note, let text = m.note {
        let pill = NSBezierPath(roundedRect: n, xRadius: 10, yRadius: 10)
        color.withAlphaComponent(0.15).setFill(); pill.fill()
        drawLine(text, attr(12, .medium, NSColor(white: 1, alpha: 0.88)), x: n.minX + 12, yTop: n.maxY - 7, width: n.width - 24)
    }

    // Подпись раздела
    var kern = attr(10.5, .semibold, NSColor(white: 1, alpha: 0.38)); kern[.kern] = 0.8
    drawLine("КУДА ПОДКЛЮЧАТЬСЯ", kern, x: body.minX + 14 + 6, yTop: L.labelTop, width: 200)

    // Группы
    for g in L.groups {
        NSColor(white: 1, alpha: 0.055).setFill()
        NSBezierPath(roundedRect: g, xRadius: 14, yRadius: 14).fill()
    }

    for (i, row) in L.rows.enumerated() {
        let r = row.rect
        let dim: CGFloat = row.enabled ? 1 : 0.45
        if f.hover == i && row.enabled {
            NSColor(white: 1, alpha: f.pressed == i ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 3, dy: 2), xRadius: 10, yRadius: 10).fill()
        }
        if !row.lastInGroup && row.kind != .quit {
            NSColor(white: 1, alpha: 0.06).setFill()
            NSRect(x: r.minX + 40, y: r.minY, width: r.width - 52, height: 1).fill()
        }
        let ic = NSPoint(x: r.minX + 21, y: r.midY)
        let titleX = r.minX + 40
        switch row.kind {
        case .profile:
            let p = row.profile!
            if p.selected {
                let c = m.busy && !m.checking ? C_AMBER : (m.on ? C_GREEN : C_GREY)
                drawColorMascot(cx: ic.x, bottom: ic.y - 6.5, w: 9.5, pose: Pose(eyes: m.on ? .open : .closed), color: c)
            } else {
                NSColor(white: 1, alpha: 0.26 * dim).setStroke()
                let c = NSBezierPath(ovalIn: NSRect(x: ic.x - 4.5, y: ic.y - 4.5, width: 9, height: 9)); c.lineWidth = 1.3; c.stroke()
            }
            let dw: CGFloat = 104
            drawLine(row.title, attr(13, p.selected ? .semibold : .regular, NSColor(white: 1, alpha: 0.92 * dim)), x: titleX, yTop: r.midY + 9, width: r.maxX - 12 - dw - titleX)
            drawLine(row.detail, attr(11.5, .regular, NSColor(white: 1, alpha: 0.42 * dim), align: .right), x: r.maxX - 12 - dw, yTop: r.midY + 7.5, width: dw)
        case .spare:
            drawSymbol("exclamationmark.triangle", center: ic, size: 11, color: NSColor(white: 1, alpha: 0.4))
            drawLine(row.title, attr(13, .regular, NSColor(white: 1, alpha: 0.7)), x: titleX, yTop: r.midY + 9, width: 180)
            drawLine(row.detail, attr(11.5, .regular, NSColor(white: 1, alpha: 0.38), align: .right), x: r.maxX - 34 - 100, yTop: r.midY + 7.5, width: 100)
            drawSymbol(row.icon, center: NSPoint(x: r.maxX - 18, y: r.midY), size: 10, color: NSColor(white: 1, alpha: 0.45), weight: .semibold)
        case .action:
            drawSymbol(row.icon, center: ic, size: 12.5, color: NSColor(white: 1, alpha: 0.72 * dim))
            drawLine(row.title, attr(13, .regular, NSColor(white: 1, alpha: 0.92 * dim)), x: titleX, yTop: r.midY + 9, width: 170)
            drawLine(row.detail, attr(11.5, .regular, NSColor(white: 1, alpha: 0.42 * dim), align: .right), x: r.maxX - 12 - 120, yTop: r.midY + 7.5, width: 120)
        case .quit:
            drawSymbol(row.icon, center: NSPoint(x: ic.x, y: r.midY + 7), size: 12.5, color: C_RED.withAlphaComponent(0.95 * dim), weight: .semibold)
            drawLine(row.title, attr(13, .medium, C_RED.withAlphaComponent(0.95 * dim)), x: titleX, yTop: r.midY + 16, width: 220)
            drawLine(row.detail, attr(11, .regular, NSColor(white: 1, alpha: 0.38)), x: titleX, yTop: r.midY - 2, width: r.width - 52)
        case .empty:
            drawLine(row.title, attr(12, .regular, NSColor(white: 1, alpha: 0.45)), x: r.minX + 14, yTop: r.midY + 8, width: r.width - 28)
        }
    }

    let foot = f.hover == -3 ? m.footerHover : m.version
    drawLine(foot, attr(10.5, f.hover == -3 ? .medium : .regular, NSColor(white: 1, alpha: f.hover == -3 ? 0.7 : 0.28), align: .center), x: body.minX, yTop: L.footerTop, width: body.width)
}

extension NSBezierPath {
    /// NSBezierPath.cgPath есть только с macOS 14 — свой перевод для macOS 12.
    var cgPathCompat: CGPath {
        let p = CGMutablePath()
        var pts = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &pts) {
            case .moveTo: p.move(to: pts[0])
            case .lineTo: p.addLine(to: pts[0])
            case .curveTo: p.addCurve(to: pts[2], control1: pts[0], control2: pts[1])
            case .closePath: p.closeSubpath()
            default: break
            }
        }
        return p
    }
}

final class IslandView: NSView {
    var frameData = IslandFrame()
    var onDown: ((NSPoint) -> Void)?
    var onUp: ((NSPoint) -> Void)?
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawIsland(frameData, in: bounds) }
    override func mouseDown(with e: NSEvent) { onDown?(convert(e.locationInWindow, from: nil)) }
    override func mouseUp(with e: NSEvent) { onUp?(convert(e.locationInWindow, from: nil)) }
}

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }   // клавиатуру у человека не отбираем
    override var canBecomeMain: Bool { false }
}

// MARK: - Режиссёр: значок + островок

final class Mascot {
    enum Phase { case hidden, opening, shown, closing }

    var now: () -> Double = { CACurrentMediaTime() }
    let headless: Bool
    weak var item: NSStatusItem?
    var panel: NSPanel?
    let view = IslandView(frame: NSRect(x: 0, y: 0, width: ISLAND_W, height: ISLAND_H))
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var icon: IconLook = .sleep
    var phase = Phase.hidden, phaseAt = 0.0, closeDur = 0.4
    var card = Card(), splashAt: Double? = nil, hideAt: Double? = nil, heyAfterClose = false
    var heyAt: Double? = nil, blinkAt: Double? = nil, blinkGen = 0
    var timer: Timer?, poll: Timer?
    var lastIconKey = ""
    var anchorX: CGFloat = ISLAND_W / 2
    var barHeight: CGFloat = NSStatusBar.system.thickness
    var panelH: CGFloat = ISLAND_H

    // Большое окно
    var expanded = false
    var model = PanelModel()
    var spareOpen = false
    var hover: Int? = nil
    var pressed: Int? = nil
    var mouse: NSPoint? = nil
    var layout: PLayout? = nil
    var body = NSRect.zero
    var knobFrom: CGFloat = 0, knobTo: CGFloat = 0, knobAt = -10.0
    var pendingSwitch: Bool? = nil
    var heroSplashAt: Double? = nil, heroHeyAt: Double? = nil
    var onAction: ((PanelAction) -> Void)?
    var onClosed: (() -> Void)?         // окно-капля втянулось (удобный момент поставить обновление)

    // Последний посчитанный кадр (для показа без окна).
    var island = IslandFrame()
    var iconPose = Pose()

    var isOpen: Bool { expanded && (phase == .opening || phase == .shown) }

    init(headless: Bool = false) { self.headless = headless }

    func attach(_ item: NSStatusItem) {
        self.item = item
        let p = IslandPanel(contentRect: NSRect(x: 0, y: 0, width: ISLAND_W, height: ISLAND_H),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.acceptsMouseMovedEvents = true
        view.autoresizingMask = [.width, .height]
        p.contentView = view
        panel = p
        view.onDown = { [weak self] q in self?.down(q) }
        view.onUp = { [weak self] q in self?.up(q) }
        // Клик мимо открытого окна (в другой программе) — втянуться обратно.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let s = self, s.isOpen else { return }
            if let w = s.item?.button?.window, w.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) { return }
            s.hide()
        }
        tick()
    }

    // MARK: Что показывать

    func setIcon(_ l: IconLook) {
        guard l != icon else { return }
        icon = l
        if l == .on { scheduleBlink() }
        tick()
    }

    func setModel(_ m: PanelModel) {
        model = m
        if !m.busy { pendingSwitch = nil }
        retargetKnob()
        if expanded && phase != .hidden { placePanel() }
        tick()
    }

    func knobValue(_ t: Double) -> CGFloat {
        let q = clamp01((t - knobAt) / 0.34)
        return knobFrom + (knobTo - knobFrom) * CGFloat(easeSpring(q))
    }

    func retargetKnob() {
        let target: CGFloat = (pendingSwitch ?? model.on) ? 1 : 0
        guard target != knobTo else { return }
        let t = now()
        knobFrom = phase == .hidden ? target : knobValue(t)
        knobTo = target; knobAt = t
    }

    /// Маленькая капля-уведомление. Если открыто большое окно — оно само всё покажет, тут только «мелькнуть».
    func show(_ c: Card, hold: Double?) {
        let t = now()
        if isOpen {
            if c.kind == .connected { heroSplashAt = t }
            tick(); return
        }
        let wasConnected = card.kind == .connected
        card = c
        if phase == .hidden || phase == .closing || expanded {
            expanded = false
            phase = .opening; phaseAt = t
            placePanel()
            panel?.ignoresMouseEvents = true
            panel?.orderFrontRegardless()
            splashAt = c.kind == .connected ? t + 0.3 : nil
        } else if c.kind == .connected && !wasConnected {
            splashAt = t
        }
        heyAfterClose = c.kind == .connected
        hideAt = hold.map { t + (phase == .opening ? 0.56 : 0) + $0 }
        tick()
    }

    /// Нажатие на значок: открыть окно или втянуть обратно.
    func toggleExpanded() { if isOpen { hide() } else { expand() } }

    func expand() {
        let t = now()
        expanded = true
        phase = .opening; phaseAt = t
        hideAt = nil; heyAfterClose = false; splashAt = nil
        hover = nil; pressed = nil
        knobFrom = (pendingSwitch ?? model.on) ? 1 : 0; knobTo = knobFrom
        placePanel()
        panel?.orderFrontRegardless()
        startPoll()
        tick()
    }

    func hide(fast: Bool = false) {
        guard phase == .opening || phase == .shown else { return }
        phase = .closing; phaseAt = now(); closeDur = fast ? 0.18 : 0.4
        hideAt = nil
        if fast { heyAfterClose = false }
        panel?.ignoresMouseEvents = true
        tick()
    }

    func hey() { heyAt = now(); tick() }

    func scheduleBlink() {
        guard !headless else { return }
        blinkGen += 1
        let g = blinkGen
        DispatchQueue.main.asyncAfter(deadline: .now() + Double.random(in: 5...11)) { [weak self] in
            guard let s = self, s.blinkGen == g else { return }
            if s.icon == .on || s.isOpen { s.blinkAt = s.now(); s.tick() }
            s.scheduleBlink()
        }
    }

    // MARK: Окно и мышь

    func wantedHeight() -> CGFloat {
        guard expanded else { return ISLAND_H }
        return panelLayout(model, spareOpen: spareOpen, x: 0, top: 0).height + TOP_GAP + SHADOW_PAD
    }

    /// Встать под значок (высота — по содержимому).
    func placePanel() {
        panelH = wantedHeight()
        guard let p = panel, let w = item?.button?.window else { return }
        let sc = w.screen ?? NSScreen.screens.first
        guard let f = sc?.frame else { return }
        barHeight = NSStatusBar.system.thickness
        let ax = w.frame.midX
        let x = min(max(ax - ISLAND_W / 2, f.minX), f.maxX - ISLAND_W)
        let frame = NSRect(x: x, y: w.frame.minY + ISLAND_RISE - panelH, width: ISLAND_W, height: panelH)
        if p.frame != frame { p.setFrame(frame, display: false) }
        anchorX = ax - x
    }

    func startPoll() {
        guard !headless, poll == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.pollMouse() }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    func rowAt(_ q: NSPoint) -> Int? {
        guard let L = layout else { return nil }
        if L.switchRect.insetBy(dx: -6, dy: -6).contains(q) { return -2 }
        if L.footerRect.contains(q) { return -3 }
        return L.rows.firstIndex { $0.rect.contains(q) && $0.action != .none }
    }

    /// Мышь опрашиваем сами: окно без фокуса движения мыши не получает. Только пока окно открыто.
    func pollMouse() {
        guard let p = panel, isOpen else { return }
        let ml = NSEvent.mouseLocation
        let q = NSPoint(x: ml.x - p.frame.minX, y: ml.y - p.frame.minY)
        let inside = body.insetBy(dx: -2, dy: -2).contains(q)
        if phase == .shown, p.ignoresMouseEvents == inside { p.ignoresMouseEvents = !inside }
        let h = inside ? rowAt(q) : nil
        let moved = mouse.map { abs($0.x - q.x) + abs($0.y - q.y) > 1.5 } ?? true
        if moved || h != hover {
            mouse = q; hover = h
            if h != pressed { pressed = nil }
            tick()
        }
    }

    func down(_ q: NSPoint) {
        guard isOpen else { return }
        pressed = rowAt(q); hover = pressed
        if let L = layout, NSRect(x: L.mascotCX - 26, y: L.mascotBottom - 4, width: 52, height: 66).contains(q) {
            heroHeyAt = now()   // ткнули в каплю — подпрыгнула
        }
        tick()
    }

    func up(_ q: NSPoint) {
        guard isOpen, let L = layout else { return }
        let i = rowAt(q)
        defer { pressed = nil; tick() }
        guard let idx = i, idx == pressed else { return }
        if idx == -3 { onAction?(.appUpdate); return }
        if idx == -2 {
            guard !model.busy else { return }
            pendingSwitch = !model.on; retargetKnob()
            onAction?(.toggle)
            return
        }
        let row = L.rows[idx]
        guard row.enabled else { return }
        if row.action == .spare {
            spareOpen.toggle(); placePanel(); return
        }
        if case .pick(let r) = row.action, row.profile?.selected == true, model.on { _ = r; return }
        onAction?(row.action)
    }

    // MARK: Кадр

    /// Один кадр: посчитать всё от времени, нарисовать, решить, нужен ли таймер дальше.
    func tick() {
        let t = now()
        var moving = false

        if let h = hideAt, t >= h, phase == .opening || phase == .shown { hide() }
        var f = IslandFrame()
        f.anchorX = anchorX
        f.card = card
        f.expanded = expanded
        f.model = model
        f.spareOpen = spareOpen
        f.hover = hover
        f.pressed = pressed
        f.knob = knobValue(t)
        if t - knobAt < 0.36 { moving = true }
        switch phase {
        case .hidden:
            f.alpha = 0
        case .opening:
            let el = t - phaseAt
            if reduceMotion {
                f.alpha = CGFloat(clamp01(el / 0.25)); f.neck = 1
            } else {
                let dur = expanded ? 0.6 : 0.56
                let q = easeDrip(clamp01(el / dur))
                f.sx = CGFloat(keyframes(q, [0, 0.28, 0.66, 0.84, 1], [0.05, 0.13, 1.035, 0.99, 1]))
                f.sy = CGFloat(keyframes(q, [0, 0.28, 0.66, 0.84, 1], [0.03, expanded ? 0.3 : 0.42, 0.965, 1.012, 1]))
                f.alpha = CGFloat(keyframes(q, [0, 0.28, 1], [0, 1, 1]))
                let nq = easeOutC(clamp01((el - 0.06) / 0.42))
                f.neck = CGFloat(keyframes(nq, [0, 0.5, 1], [0, 1.2, 1]))
            }
            if el >= (expanded ? 0.6 : 0.56) { phase = .shown; phaseAt = t }
            moving = true
        case .shown:
            f.alpha = 1; f.neck = 1
        case .closing:
            let el = t - phaseAt
            if reduceMotion {
                f.alpha = CGFloat(1 - clamp01(el / 0.2)); f.neck = 1
            } else {
                let delay = closeDur > 0.3 ? 0.06 : 0
                let q = easeSuck(clamp01((el - delay) / (closeDur - delay)))
                f.sx = CGFloat(keyframes(q, [0, 0.18, 0.7, 1], [1, 1.02, 0.13, 0.05]))
                f.sy = CGFloat(keyframes(q, [0, 0.18, 0.7, 1], [1, 0.98, 0.42, 0.03]))
                f.alpha = CGFloat(keyframes(q, [0, 0.7, 1], [1, 1, 0]))
                f.neck = CGFloat(1 - easeInC(clamp01(el / max(closeDur - 0.12, 0.1))))
            }
            moving = true
            if el >= (reduceMotion ? 0.2 : closeDur) {
                phase = .hidden; f.alpha = 0
                if !headless { panel?.orderOut(nil) }
                poll?.invalidate(); poll = nil
                if expanded { expanded = false; hover = nil; pressed = nil; mouse = nil; if !headless { onClosed?() } }
                if heyAfterClose { heyAfterClose = false; heyAt = t }
            }
        }

        // Капля внутри: маленькая (уведомление) или большая (герой окна).
        var mp = Pose()
        let kind = f.expanded ? model.kind : card.kind
        let w: CGFloat = f.expanded ? 40 : 25
        switch kind {
        case .connecting:
            mp.look = CGFloat(sin(t * 2.8)); mp.dy = CGFloat(abs(sin(t * 5.6))) * (f.expanded ? 2 : 1.4)
            if phase != .hidden { moving = true }
        case .off:
            mp.eyes = .closed
        case .connected, .error:
            if f.expanded, let m = mouse, let L = layout {
                let c = NSPoint(x: L.mascotCX, y: L.mascotBottom + w * 0.55)
                let dx = m.x - c.x, dy = m.y - c.y, d = max(hypot(dx, dy), 1), k = min(1, d / 90)
                mp.look = dx / d * k; mp.lookY = dy / d * k
            }
        }
        let sAt = f.expanded ? heroSplashAt : splashAt
        if kind == .connected, let s = sAt {
            let el = t - s
            if el >= 0 {
                if !reduceMotion { let hp = heyPose(el, height: f.expanded ? 9 : 7); mp.dy = hp.dy; mp.sx = hp.sx; mp.sy = hp.sy }
                mp.eyes = el < 1.9 ? .joy : .open
                f.splash = reduceMotion ? nil : el
                if el < 1.95 && phase != .hidden { moving = true }
            }
        }
        if f.expanded, let h = heroHeyAt {
            let el = t - h
            if el < HEY_DUR {
                let hp = heyPose(el, height: 6); mp.dy = hp.dy; mp.sx = hp.sx; mp.sy = hp.sy
                if kind != .off { mp.eyes = .joy }
                moving = true
            } else { heroHeyAt = nil }
        }
        if let b = blinkAt, f.expanded, mp.eyes == .open {
            let el = t - b
            if el < 0.18 { mp.blink = CGFloat(keyframes(el / 0.18, [0, 0.45, 1], [1, 0.08, 1])); moving = true }
        }
        f.pose = mp

        let bounds = NSRect(x: 0, y: 0, width: ISLAND_W, height: panelH)
        let (b, L) = islandBody(f, bounds: bounds)
        body = b; layout = L
        island = f
        if !headless, phase != .hidden || f.alpha > 0 {
            if phase == .opening && !expanded { placePanel(); f.anchorX = anchorX; island = f }
            view.frameData = f
            view.needsDisplay = true
        }

        // Значок
        var ip = Pose()
        switch icon {
        case .sleep: ip.eyes = .closed
        case .looking:
            ip.look = CGFloat(sin(t * 2.8))
            moving = true
        case .on, .alarm: break
        }
        if let h = heyAt {
            let el = t - h
            if el < 1.6 {
                if !reduceMotion { let hp = heyPose(el, height: 2.6); ip.dy = hp.dy; ip.sx = hp.sx; ip.sy = hp.sy }
                if icon == .on { ip.eyes = el > 0.08 ? .joy : .open }
                moving = true
            } else { heyAt = nil }
        }
        if let b = blinkAt {
            let el = t - b
            if el < 0.18 {
                if icon == .on { ip.blink = CGFloat(keyframes(el / 0.18, [0, 0.45, 1], [1, 0.08, 1])) }
                moving = true
            } else { blinkAt = nil }
        }
        iconPose = ip
        if !headless, let btn = item?.button {
            let key = "\(icon)|\(Int(ip.dy * 10))|\(Int(ip.sx * 100))|\(Int(ip.sy * 100))|\(ip.eyes)|\(Int(ip.look * 10))|\(Int(ip.blink * 10))"
            if key != lastIconKey {
                lastIconKey = key
                btn.image = mascotIcon(icon, pose: ip, barHeight: barHeight)
                btn.imageScaling = .scaleNone
                btn.title = ""
            }
        }

        // Таймер только пока что-то движется.
        if headless { return }
        if moving || (hideAt != nil && phase != .hidden) {
            if timer == nil {
                let tm = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
                RunLoop.main.add(tm, forMode: .common)
                timer = tm
            }
        } else {
            timer?.invalidate(); timer = nil
        }
    }
}

let easeSpring = cubicBezier(0.3, 1.32, 0.45, 1)

// MARK: - Показ без приложения (VB_ANIM=папка): кадры роликов и листы состояний (данные выдуманные)

func writePNG(_ rep: NSBitmapImageRep, _ path: String) {
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

func makeRep(_ w: CGFloat, _ h: CGFloat, scale: CGFloat, _ draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// Шаблонный значок, покрашенный как macOS красит его в тёмной строке меню.
func drawTinted(_ img: NSImage, at p: NSPoint, color: NSColor) {
    let tinted = NSImage(size: img.size, flipped: false) { r in
        img.draw(in: r)
        color.set()
        r.fill(using: .sourceAtop)
        return true
    }
    tinted.draw(at: p, from: .zero, operation: .sourceOver, fraction: 1)
}

/// Профили для показа: свой сервер с каскадом, как их создаёт «Свой сервер».
func demoProfiles(selected: String) -> [PanelProfile] {
    let list: [(String, String)] = [
        ("⚡ Авто", "сам выбирает"), ("Каскад", "VLESS Reality"), ("Выход напрямую", "VLESS Reality"),
    ]
    return list.map { PanelProfile(remark: $0.0, detail: $0.1, selected: $0.0 == selected) }
}

func demoModel(_ state: String, profile: String = "⚡ Авто", entry: String = "Каскад") -> PanelModel {
    var m = PanelModel()
    m.version = "VPN Бюро 1.0 · обновляется само"
    m.profiles = demoProfiles(selected: profile)
    m.subInfo = "сегодня 14:23"
    m.netRow = "весь трафик"
    switch state {
    case "start":
        m.profiles = []; m.needLink = true; m.serverRow = true; m.subInfo = ""
        m.kind = .off; m.on = false; m.title = "Подключите свой сервер"; m.sub = "«Свой сервер» — по IP и паролю"; m.sub2 = "или вставьте свою ссылку или ключ"
    case "off":
        m.kind = .off; m.on = false; m.title = "VPN выключен"; m.sub = "Интернет идёт напрямую"; m.sub2 = "Включить — переключатель справа"
    case "busy":
        m.kind = .connecting; m.on = false; m.busy = true; m.title = "Подключаю VPN…"; m.sub = profile
    case "switch":
        m.kind = .connecting; m.on = true; m.busy = true; m.title = "Переключаю…"; m.sub = profile
    case "error":
        m.kind = .error; m.on = true; m.title = "Связи через VPN нет"; m.sub = "Выберите «⚡ Авто»"; m.sub2 = "или нажмите «Обновить подписку»"
    default:
        m.kind = .connected; m.on = true; m.title = "Подключено"; m.sub = entry + "  →  🇳🇱 Нидерланды"
        m.sub2 = "ИИ (Claude, ChatGPT): 🇳🇱 Нидерланды"; m.exitIP = "203.0.113.10"
    }
    return m
}

func renderDemo(_ dir: String) {
    let fm = FileManager.default
    let W: CGFloat = 520, bar: CGFloat = 24, iconX: CGFloat = 330
    var clock = 0.0

    func wallpaper(_ w: CGFloat, _ h: CGFloat) {
        NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.19, blue: 0.26, alpha: 1), NSColor(srgbRed: 0.27, green: 0.25, blue: 0.33, alpha: 1)])?
            .draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -90)
    }
    func menuBar(_ w: CGFloat, _ h: CGFloat, _ m: Mascot) {
        NSColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 0.92).setFill()
        NSRect(x: 0, y: h - bar, width: w, height: bar).fill()
        let clockA = attr(13, .regular, NSColor(white: 1, alpha: 0.92))
        NSAttributedString(string: "Пт 4 дек.  14:05", attributes: clockA).draw(at: NSPoint(x: w - 118, y: h - bar + 4))
        NSAttributedString(string: "", attributes: clockA).draw(at: NSPoint(x: 14, y: h - bar + 4))
        NSAttributedString(string: "Finder", attributes: attr(13, .semibold, NSColor(white: 1, alpha: 0.92))).draw(at: NSPoint(x: 36, y: h - bar + 4))
        drawTinted(mascotIcon(m.icon, pose: m.iconPose, barHeight: bar), at: NSPoint(x: iconX, y: h - bar), color: NSColor(white: 1, alpha: 0.95))
    }
    func cursor(_ p: NSPoint) {
        let a = NSBezierPath()
        a.move(to: p); a.line(to: NSPoint(x: p.x, y: p.y - 17)); a.line(to: NSPoint(x: p.x + 4.5, y: p.y - 13))
        a.line(to: NSPoint(x: p.x + 7.5, y: p.y - 19.5)); a.line(to: NSPoint(x: p.x + 10, y: p.y - 18.5))
        a.line(to: NSPoint(x: p.x + 7, y: p.y - 12)); a.line(to: NSPoint(x: p.x + 12.5, y: p.y - 12)); a.close()
        NSColor.black.setFill(); a.fill(); NSColor.white.setStroke(); a.lineWidth = 1.2; a.stroke()
    }

    // 1) Уведомление-капля: спит → «Включить VPN» → подключаю → подключено (мелькнул) → втянулся → «хе-хей».
    do {
        try? fm.createDirectory(atPath: dir + "/frames", withIntermediateDirectories: true)
        let Hh: CGFloat = 190
        clock = 0
        let m = Mascot(headless: true)
        m.now = { clock }
        m.barHeight = bar
        m.anchorX = ISLAND_W / 2
        let origin = NSPoint(x: iconX + 9 - ISLAND_W / 2, y: Hh - bar + ISLAND_RISE - ISLAND_H)
        var events: [(Double, () -> Void)] = [
            (0.5, { m.setIcon(.looking); m.show(Card(kind: .connecting, title: "Подключаю VPN…", sub: "⚡ Авто"), hold: nil) }),
            (2.1, { m.setIcon(.on); m.show(Card(kind: .connected, title: "Подключено", sub: "Каскад  →  🇳🇱 Нидерланды"), hold: 2.3) }),
            (6.3, { m.blinkAt = clock }),
            (7.3, { m.setIcon(.looking) }),
            (8.0, { m.setIcon(.sleep); m.show(Card(kind: .off, title: "VPN выключен", sub: "Интернет идёт напрямую"), hold: 1.6) }),
        ]
        var n = 0
        while clock <= 10.6 {
            while let e = events.first, e.0 <= clock { e.1(); events.removeFirst() }
            m.tick()
            writePNG(makeRep(W, Hh, scale: 2) {
                wallpaper(W, Hh); menuBar(W, Hh, m)
                NSGraphicsContext.saveGraphicsState()
                let tr = NSAffineTransform(); tr.translateX(by: origin.x, yBy: origin.y); tr.concat()
                drawIsland(m.island, in: NSRect(x: 0, y: 0, width: ISLAND_W, height: ISLAND_H))
                NSGraphicsContext.restoreGraphicsState()
            }, String(format: "%@/frames/f%04d.png", dir, n))
            n += 1; clock += 1 / 60
        }
        print("уведомление: кадров \(n)")
    }

    // 2) Окно: нажали на каплю → вытекло окно (спит) → переключатель → подключаю → подключено (мелькнул) →
    //    курсор по списку, глаза следят → «Каскад» → переключаю → подключено → клик мимо → втянулось.
    do {
        try? fm.createDirectory(atPath: dir + "/panel", withIntermediateDirectories: true)
        clock = 0
        let m = Mascot(headless: true)
        m.now = { clock }
        m.barHeight = bar
        m.anchorX = ISLAND_W / 2
        m.setModel(demoModel("off"))
        let Hh: CGFloat = panelLayout(m.model, spareOpen: false, x: 0, top: 0).height + TOP_GAP + SHADOW_PAD + 30
        func origin() -> NSPoint { NSPoint(x: iconX + 9 - ISLAND_W / 2, y: Hh - bar + ISLAND_RISE - m.panelH) }
        var cur = NSPoint(x: iconX + 12, y: Hh - 10)
        var path: [(Double, Double, NSPoint, NSPoint)] = []   // от, до, откуда, куда (координаты сцены)
        func rowCenter(_ title: String) -> NSPoint {
            guard let L = m.layout, let r = L.rows.first(where: { $0.title == title }) else { return cur }
            let o = origin(); return NSPoint(x: o.x + r.rect.midX - 40, y: o.y + r.rect.midY)
        }
        func switchCenter() -> NSPoint { let o = origin(); let r = m.layout!.switchRect; return NSPoint(x: o.x + r.midX, y: o.y + r.midY) }
        func moveTo(_ p: NSPoint, _ a: Double, _ b: Double) { path.append((a, b, cur, p)); cur = p }
        func press(_ p: NSPoint) { let o = origin(); let q = NSPoint(x: p.x - o.x, y: p.y - o.y); m.down(q); m.up(q) }
        m.onAction = { a in
            switch a {
            case .toggle: m.setIcon(.looking); m.setModel(demoModel("busy"))
            case .pick(let r): m.setIcon(.looking); m.setModel(demoModel("switch", profile: r))
            default: break
            }
        }
        m.tick()
        var events: [(Double, () -> Void)] = [
            (0.4, { m.expand() }),
            (1.2, { moveTo(switchCenter(), 1.2, 1.9) }),
            (2.1, { press(switchCenter()) }),
            (3.7, { m.setIcon(.on); m.setModel(demoModel("on")); m.show(Card(kind: .connected), hold: nil) }),
            (5.6, { moveTo(rowCenter("Выход напрямую"), 5.6, 6.3) }),
            (6.4, { moveTo(rowCenter("Каскад"), 6.4, 6.8) }),
            (7.0, { press(rowCenter("Каскад")) }),
            (8.6, { m.setIcon(.on); m.setModel(demoModel("on", profile: "Каскад")); m.show(Card(kind: .connected), hold: nil) }),
            (10.4, { moveTo(NSPoint(x: 60, y: 120), 10.4, 11.0) }),
            (11.2, { m.hide() }),
        ]
        var n = 0
        while clock <= 12.2 {
            while let e = events.first, e.0 <= clock { e.1(); events.removeFirst() }
            // курсор
            var c = cur
            if let seg = path.last(where: { $0.0 <= clock }) {
                let q = CGFloat(easeInOutC(clamp01((clock - seg.0) / (seg.1 - seg.0))))
                c = NSPoint(x: seg.2.x + (seg.3.x - seg.2.x) * q, y: seg.2.y + (seg.3.y - seg.2.y) * q)
            }
            if m.isOpen {
                let o = origin(); let q = NSPoint(x: c.x - o.x, y: c.y - o.y)
                m.mouse = q
                m.hover = m.body.contains(q) ? m.rowAt(q) : nil
            }
            m.tick()
            let frameH = Hh
            writePNG(makeRep(W, frameH, scale: 2) {
                wallpaper(W, frameH); menuBar(W, frameH, m)
                NSGraphicsContext.saveGraphicsState()
                let o = origin()
                let tr = NSAffineTransform(); tr.translateX(by: o.x, yBy: o.y); tr.concat()
                drawIsland(m.island, in: NSRect(x: 0, y: 0, width: ISLAND_W, height: m.panelH))
                NSGraphicsContext.restoreGraphicsState()
                cursor(c)
            }, String(format: "%@/panel/f%04d.png", dir, n))
            n += 1; clock += 1 / 60
        }
        print("окно: кадров \(n), высота сцены \(Int(Hh))")
    }

    // 3) Окно в каждом состоянии — картинками.
    let states: [(String, String)] = [("start", "окно-первый-запуск"), ("on", "окно-подключено"), ("off", "окно-выключено"), ("busy", "окно-подключаю"), ("error", "окно-нет-связи")]
    for (st, name) in states {
        var f = IslandFrame()
        f.expanded = true; f.alpha = 1; f.neck = 1; f.anchorX = ISLAND_W / 2
        f.model = demoModel(st)
        if st == "on" { f.model.note = "✅ Связь есть — выход через Нидерланды" }
        f.knob = f.model.on || st == "busy" ? 1 : 0
        if st == "off" || st == "start" { f.pose.eyes = .closed }
        if st == "busy" { f.pose.look = -0.8 }
        if st == "on" { f.hover = 2; f.spareOpen = true }
        let L = panelLayout(f.model, spareOpen: f.spareOpen, x: 0, top: 0)
        let h = L.height + TOP_GAP + SHADOW_PAD
        let rep = makeRep(ISLAND_W, h + 21, scale: 2) {
            wallpaper(ISLAND_W, h + 21)
            NSColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 0.92).setFill()
            NSRect(x: 0, y: h - ISLAND_RISE, width: ISLAND_W, height: 24).fill()
            let look: IconLook = st == "busy" ? .looking : st == "on" ? .on : (st == "off" || st == "start") ? .sleep : .alarm
            var ip = Pose(); if look == .sleep { ip.eyes = .closed }
            drawTinted(mascotIcon(look, pose: ip, barHeight: 24), at: NSPoint(x: ISLAND_W / 2 - 9, y: h - ISLAND_RISE), color: .white)
            drawIsland(f, in: NSRect(x: 0, y: 0, width: ISLAND_W, height: h))
        }
        writePNG(rep, "\(dir)/\(name).png")
    }

    // 4) Значки как есть: 1x (экран MacBook Air 2017) и 2x.
    let looks: [(IconLook, Pose)] = [(.sleep, Pose(eyes: .closed)), (.looking, Pose(look: -1)), (.on, Pose()), (.on, Pose(eyes: .joy)), (.alarm, Pose())]
    for scale: CGFloat in [1, 2] {
        for light in [false, true] {
            let rep = makeRep(CGFloat(looks.count) * 26 + 8, 24, scale: scale) {
                (light ? NSColor(white: 0.93, alpha: 1) : NSColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1)).setFill()
                NSRect(x: 0, y: 0, width: CGFloat(looks.count) * 26 + 8, height: 24).fill()
                for (i, (l, p)) in looks.enumerated() {
                    drawTinted(mascotIcon(l, pose: p, barHeight: 24), at: NSPoint(x: 6 + CGFloat(i) * 26, y: 0),
                               color: light ? NSColor(white: 0, alpha: 0.85) : NSColor(white: 1, alpha: 0.95))
                }
            }
            writePNG(rep, "\(dir)/icons-\(Int(scale))x-\(light ? "light" : "dark").png")
        }
    }
}
