// Маскот «Капля» и островок под значком (родня «островку» Щита ИИ, но без WebKit:
// всё рисуется своим кодом — на старом MacBook Air 2017 это легче и не держит лишний процесс).
//
// Значок в строке меню — монохромная капля с глазами:
//   выключен — контур, глаза закрыты (спит); подключаю — контур, глаза бегают;
//   подключено — залитая капля; нет связи — контур и «!».
// Островок — тёмная капля, которая «вытекает» из значка, показывает, что происходит,
// на подключении «мелькает» (вспышка, кольцо, блик, капля подпрыгивает ^^) и втягивается обратно,
// после чего маленькая капля в строке меню делает «хе-хей» — прыжок.
// Анимация считается от времени (tick), таймер работает только пока что-то движется.
import AppKit

// MARK: - Кривые и ключевые кадры

/// cubic-bezier как в CSS (решаем x(t) делением пополам — надёжно на любых точках).
func cubicBezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> (Double) -> Double {
    func b(_ t: Double, _ a: Double, _ c: Double) -> Double { 3 * a * t * (1 - t) * (1 - t) + 3 * c * t * t * (1 - t) + t * t * t }
    return { x in
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<24 {
            t = (lo + hi) / 2
            if b(t, x1, x2) < x { lo = t } else { hi = t }
        }
        return b(t, y1, y2)
    }
}
let easeDrip = cubicBezier(0.22, 0.75, 0.3, 1)
let easeSuck = cubicBezier(0.5, 0, 0.75, 0.2)
let easeOutC = cubicBezier(0, 0, 0.58, 1)
let easeInC = cubicBezier(0.42, 0, 1, 1)
let easeInOutC = cubicBezier(0.42, 0, 0.58, 1)

/// Значение по ключевым кадрам (смещения растут). smooth — плавно внутри каждого отрезка.
func keyframes(_ p: Double, _ offs: [Double], _ vals: [Double], smooth: Bool = false) -> Double {
    if p <= offs[0] { return vals[0] }
    for i in 1..<offs.count where p <= offs[i] {
        var f = (p - offs[i - 1]) / max(offs[i] - offs[i - 1], 1e-9)
        if smooth { f = f * f * (3 - 2 * f) }
        return vals[i - 1] + (vals[i] - vals[i - 1]) * f
    }
    return vals[vals.count - 1]
}

func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }

// MARK: - Капля

enum Eyes { case open, joy, closed }

struct Pose {
    var sx: CGFloat = 1, sy: CGFloat = 1, dy: CGFloat = 0
    var eyes: Eyes = .open
    var look: CGFloat = 0      // −1…1, куда смотрят глаза (влево-вправо)
    var lookY: CGFloat = 0     // −1…1, вниз-вверх
    var blink: CGFloat = 1     // 1 — открыты, 0 — моргнул
}

/// Прыжок «хе-хей»: присела → взлетела вытянувшись → приземлилась сплющившись → успокоилась.
let HEY_OFFS: [Double] = [0, 0.10, 0.30, 0.44, 0.60, 0.74, 0.88, 1]
let HEY_DY: [Double] = [0, 0, 0.85, 1, 0, 0, 0, 0]
let HEY_SX: [Double] = [1, 1.14, 0.9, 1, 1.12, 0.96, 1.01, 1]
let HEY_SY: [Double] = [1, 0.84, 1.12, 1, 0.86, 1.04, 0.99, 1]
let HEY_DUR = 0.85

func heyPose(_ el: Double, height: CGFloat) -> Pose {
    var p = Pose()
    let q = el / HEY_DUR
    p.dy = CGFloat(keyframes(q, HEY_OFFS, HEY_DY, smooth: true)) * height
    p.sx = CGFloat(keyframes(q, HEY_OFFS, HEY_SX, smooth: true))
    p.sy = CGFloat(keyframes(q, HEY_OFFS, HEY_SY, smooth: true))
    p.eyes = el > 0.08 && el < 1.6 ? .joy : .open
    return p
}

/// Контур капли. Единицы — ширина w; низ круга v = −0.5, кончик v = 0.98. Масштаб — от нижней точки.
func dropletPath(cx: CGFloat, bottom: CGFloat, w: CGFloat, pose: Pose) -> NSBezierPath {
    let by = bottom + pose.dy
    func p(_ u: CGFloat, _ v: CGFloat) -> NSPoint { NSPoint(x: cx + u * w * pose.sx, y: by + (v + 0.5) * w * pose.sy) }
    let b = NSBezierPath()
    b.move(to: p(0, 0.98))
    b.curve(to: p(0.5, 0), controlPoint1: p(0.12, 0.8), controlPoint2: p(0.5, 0.44))
    b.curve(to: p(0, -0.5), controlPoint1: p(0.5, -0.276), controlPoint2: p(0.276, -0.5))
    b.curve(to: p(-0.5, 0), controlPoint1: p(-0.276, -0.5), controlPoint2: p(-0.5, -0.276))
    b.curve(to: p(0, 0.98), controlPoint1: p(-0.5, 0.44), controlPoint2: p(-0.12, 0.8))
    b.close()
    return b
}

/// Глаза: залитые овалы (open) или линии (joy ^ ^, closed ‿ ‿). Возвращает (заливка, обводка).
func eyePaths(cx: CGFloat, bottom: CGFloat, w: CGFloat, pose: Pose, lineWidth: CGFloat) -> (NSBezierPath, NSBezierPath) {
    let fill = NSBezierPath(), line = NSBezierPath()
    line.lineWidth = lineWidth; line.lineCapStyle = .round; line.lineJoinStyle = .round
    let by = bottom + pose.dy
    let ey = by + (0.5 - 0.06) * w * pose.sy
    for side: CGFloat in [-1, 1] {
        let ex = cx + (side * 0.2 + pose.look * 0.07) * w * pose.sx
        let ey = ey + pose.lookY * 0.05 * w * pose.sy
        switch pose.eyes {
        case .open:
            let ew = 0.16 * w, eh = max(0.24 * w * pose.blink, lineWidth * 0.8)
            fill.appendOval(in: NSRect(x: ex - ew / 2, y: ey - eh / 2, width: ew, height: eh))
        case .joy:
            let a = 0.095 * w
            line.move(to: NSPoint(x: ex - a, y: ey - a * 0.45))
            line.line(to: NSPoint(x: ex, y: ey + a * 0.6))
            line.line(to: NSPoint(x: ex + a, y: ey - a * 0.45))
        case .closed:
            let a = (w < 16 ? 0.07 : 0.095) * w
            line.move(to: NSPoint(x: ex - a, y: ey + a * 0.1))
            line.curve(to: NSPoint(x: ex + a, y: ey + a * 0.1),
                       controlPoint1: NSPoint(x: ex - a * 0.5, y: ey - a * 0.6),
                       controlPoint2: NSPoint(x: ex + a * 0.5, y: ey - a * 0.6))
        }
    }
    return (fill, line)
}

enum IconLook { case sleep, looking, on, alarm }

/// Значок для строки меню (шаблон: macOS сама красит в цвет строки меню).
func mascotIcon(_ look: IconLook, pose: Pose, barHeight: CGFloat) -> NSImage {
    let wide = look == .alarm
    let img = NSImage(size: NSSize(width: wide ? 21 : 18, height: barHeight), flipped: false) { _ in
        let w: CGFloat = 11
        let cx: CGFloat = 9
        let bottom = floor((barHeight - w * 1.48) / 2) + 0.5
        let body = dropletPath(cx: cx, bottom: bottom, w: w, pose: pose)
        let (ef, el) = eyePaths(cx: cx, bottom: bottom, w: w, pose: pose, lineWidth: 1.25)
        NSColor.black.set()
        if look == .on {
            body.fill()
            // глаза — прорези в залитой капле
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            ef.fill(); el.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        } else {
            body.lineWidth = 1.3
            body.stroke()
            ef.fill(); el.stroke()
        }
        if wide {   // «!» справа
            NSBezierPath(roundedRect: NSRect(x: 17.2, y: bottom + 5.2, width: 1.8, height: 7.4), xRadius: 0.9, yRadius: 0.9).fill()
            NSBezierPath(ovalIn: NSRect(x: 17.1, y: bottom + 1.6, width: 2, height: 2)).fill()
        }
        return true
    }
    img.isTemplate = true
    img.accessibilityDescription = "VPN Бюро"
    return img
}

/// Цветная капля для островка: объём градиентом, блик, тёмные глаза.
func drawColorMascot(cx: CGFloat, bottom: CGFloat, w: CGFloat, pose: Pose, color: NSColor) {
    let body = dropletPath(cx: cx, bottom: bottom, w: w, pose: pose)
    let light = color.blended(withFraction: 0.38, of: .white) ?? color
    let deep = color.blended(withFraction: 0.18, of: .black) ?? color
    NSGradient(colors: [light, color, deep], atLocations: [0, 0.55, 1], colorSpace: .sRGB)?.draw(in: body, angle: -90)
    // блик слева сверху
    let by = bottom + pose.dy
    let hl = NSBezierPath(ovalIn: NSRect(x: cx + (-0.33) * w * pose.sx, y: by + 0.62 * w * pose.sy,
                                         width: 0.15 * w * pose.sx, height: 0.24 * w * pose.sy))
    NSColor(white: 1, alpha: 0.55).setFill(); hl.fill()
    let (ef, el) = eyePaths(cx: cx, bottom: bottom, w: w, pose: pose, lineWidth: 2.1)
    let ink = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    ink.setFill(); ink.setStroke()
    ef.fill(); el.stroke()
}

