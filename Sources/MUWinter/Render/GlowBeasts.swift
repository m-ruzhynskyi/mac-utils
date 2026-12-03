import CoreGraphics
import Foundation

// Формы сияющих зверей (перенос `BEASTS`, `legSeg`, `ANTLER`, `OWL_PRIM` из макета v6).
// Единицы макета, морда смотрит вправо, земля y = 0.

extension GlowPainter {
    private static func P(_ d: String) -> CGPath { SVGPath.parse(d) }
    private static func sm(_ a: Double, _ b: Double, _ x: Double) -> Double { Fur.smooth01(a, b, x) }
    private static func sq(_ v: Double) -> Double { v * v }

    /// Рога: ветви ближнего и дальнего рога (дальний — сдвинут и приглушён).
    static let antler: [(pts: [CGPoint], far: Bool)] = {
        let near: [[(Double, Double)]] = [
            [(1, -3), (0, -7.5), (-2.4, -12.5), (-3.4, -17.5), (-2.2, -22.5), (0.6, -26)],
            [(0, -7.5), (3.8, -10), (5.4, -13.2)],
            [(-2.4, -12.5), (1.6, -15.6), (2.8, -19)],
            [(-3.4, -17.5), (-0.2, -20.6), (0.4, -23.6)],
            [(-2.2, -22.5), (-5.4, -25.6), (-6.6, -28.4)],
        ]
        var out: [([CGPoint], Bool)] = []
        for far in [true, false] {
            for pts0 in near {
                out.append((pts0.map { far ? CGPoint(x: $0.0 * 0.9 + 2.4, y: $0.1 * 0.94 + 0.4) : CGPoint(x: $0.0, y: $0.1) }, far))
            }
        }
        return out
    }()

    /// Маховые перья совы: основание → кончик.
    static let owlPrim: [(CGPoint, CGPoint)] = (0...5).map { i in
        let t = Double(i) / 5
        let b = CGPoint(x: WinterMath.lerp(1.6, -8, t), y: WinterMath.lerp(-15, -13.4, t))
        let th = WinterMath.lerp(0.12, -0.62, t), L = 12.6 - Double(i) * 1.2
        return (b, CGPoint(x: b.x + sin(th) * L, y: b.y - cos(th) * L))
    }

    /// Сегмент ноги вдоль +y от 0 до L: сверху широкий и уходит в тело (без шва), книзу тоньше; `bulge` — мышца сзади.
    static func legSeg(_ L: Double, _ wt: Double, _ wb: Double, _ seed: Int, up: Double = 2, bulge: Double = 0, bright: Double = 0) -> GlowPartDef {
        let h = wt / 2, b = wb / 2
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -h - bulge, y: -up))
        p.addCurve(to: CGPoint(x: h, y: -up), control1: CGPoint(x: -h - bulge, y: -up - wt * 0.7), control2: CGPoint(x: h, y: -up - wt * 0.7))
        p.addCurve(to: CGPoint(x: b, y: L), control1: CGPoint(x: h * 0.95, y: L * 0.45), control2: CGPoint(x: b + 0.15, y: L * 0.75))
        p.addCurve(to: CGPoint(x: -b, y: L), control1: CGPoint(x: b, y: L + wb * 0.8), control2: CGPoint(x: -b, y: L + wb * 0.8))
        p.addCurve(to: CGPoint(x: -h - bulge, y: -up), control1: CGPoint(x: -b - 0.15, y: L * 0.75), control2: CGPoint(x: -h * 0.9 - bulge * 0.8, y: L * 0.4))
        p.closeSubpath()
        return GlowPartDef(seed: seed, box: CGRect(x: -h - bulge - 0.6, y: -up - wt * 0.8, width: wt + bulge + 1.2, height: L + up + wt * 0.8 + wb + 0.6),
                           dens: 6.5, len: (0.4, 1), path: p, noFill: true, flow: { x, _ in (x * 0.18, 1) },
                           weight: { _, y in (0.15 + 0.6 * sm(-up, L * 0.3, y)) + bright * sm(L * 0.35, L, y) })
    }

    static func defs(_ kind: GlowKind) -> [String: GlowPartDef] {
        switch kind {
        case .fox: return [
            "torso": GlowPartDef(seed: 31, box: CGRect(x: -19, y: -29, width: 41, height: 20), dens: 4, len: (0.7, 1.6),
                path: P("M12,-21.5 C4,-23.2 -6,-22.8 -13,-20.8 C-17.2,-19.6 -18.4,-15.4 -16.2,-12.6 C-14.8,-11 -12.6,-10.3 -10.4,-10.8 C-7,-12.2 0,-12.8 6,-12.2 C9,-11.8 11,-10.6 12.8,-10.2 C15.4,-10.6 17,-13.6 17.4,-16.4 C18.6,-19 19.6,-21.6 20.4,-24 L16.4,-27.6 C15.4,-25 14,-22.8 12,-21.5 Z"),
                flow: { x, y in (x > 13 ? -0.2 : -1, y > -14 ? 1 : x > 13 ? 0.8 : 0.22) },
                weight: { x, y in 0.35 + 0.65 * exp(-(sq(x - 14) / 50 + sq(y + 17) / 30)) + 0.2 * exp(-(sq(x + 13) / 30 + sq(y + 15) / 20)) }),
            "head": GlowPartDef(seed: 33, box: CGRect(x: -6, y: -12, width: 19, height: 18), dens: 5, len: (0.5, 1.1),
                path: P("M-4.5,2.5 C-5.6,-.5 -4.8,-3.6 -2.6,-5.2 L-2.4,-11 C-.8,-9 .2,-7.4 .6,-6.2 C1.4,-6.6 2.2,-6.6 2.8,-6.4 L3.6,-11.4 C4.6,-9.2 4.8,-7 4.4,-5.2 C6.4,-4 8.8,-2.4 11.4,-1.2 C12,-.6 11.8,.2 11,.5 C8.6,1.2 6,2 4,3 C2.6,4.6 .4,5.4 -1.6,5 C-3,4.6 -4,3.8 -4.5,2.5 Z"),
                flow: { x, y in y < -5.5 ? (0.1, -1) : x > 4 ? (-1, 0.08) : (-0.8, 0.7) },
                weight: { x, y in 0.45 + 0.55 * exp(-(sq(x - 2.5) / 18 + sq(y + 2) / 10)) },
                custom: { k in k.line(k.ax, [CGPoint(x: 5.4, y: -2.6), CGPoint(x: 6.6, y: -2.1)], 0.5, 0.7); k.line(k.ax, [CGPoint(x: 11.2, y: -0.3), CGPoint(x: 11.3, y: -0.2)], 0.9, 0.9) }),
            "fu": legSeg(7.2, 4.4, 1.9, 61, up: 2.6), "fl": legSeg(5.8, 2.2, 1.5, 62, up: 1.4, bright: 0.45),
            "hu": legSeg(7.4, 5.4, 2, 63, up: 3, bulge: 1.2), "hl": legSeg(6.2, 2.4, 1.5, 64, up: 1.4, bright: 0.45),
            "paw": GlowPartDef(seed: 65, box: CGRect(x: -1.4, y: -1.5, width: 4.6, height: 2.8), dens: 8, len: (0.3, 0.65),
                path: P("M-.9,-.6 C-.6,-1.3 1.6,-1.4 2.6,-.7 C3.2,-.2 3,.6 2.2,.8 C1,1 -.6,.9 -1,.3 Z"), flow: { _, _ in (1, -0.2) }, weight: { _, _ in 0.95 }),
            "tail": GlowPartDef(seed: 35, box: CGRect(x: -28, y: -8, width: 30, height: 13), dens: 4, len: (1, 2.3),
                path: P("M1,-2 C-5,-5.5 -13,-7 -20,-5.6 C-24.5,-4.6 -27.5,-1.6 -26.6,1 C-25.4,3.6 -21,4.4 -15,3.6 C-9,2.8 -4,2 1,2 Z"),
                flow: { _, y in (-1, y * 0.1) }, weight: { x, _ in 0.35 + 0.65 * sm(-16, -25, x) }),
        ]
        case .deer: return [
            "torso": GlowPartDef(seed: 41, box: CGRect(x: -23, y: -31, width: 41, height: 16), dens: 4, len: (0.6, 1.4),
                path: P("M12,-29 C3,-30 -8,-29.6 -14.5,-27.6 C-18.6,-26.4 -20,-22.6 -19,-19.6 C-18.2,-17.4 -16.4,-16 -14,-16 C-8.5,-17.4 2,-17.8 8,-17.2 C11,-16.8 13,-16.2 14.4,-16.6 C16.8,-18.4 17.6,-22.4 16.6,-25.6 C15.6,-27.6 14,-28.8 12,-29 Z M-18.8,-27.6 C-21,-28 -22,-26 -21,-24.6 C-20.2,-23.8 -19,-24.6 -18.6,-25.6 Z"),
                flow: { x, y in (x > 12 ? -0.3 : -1, y > -19 ? 0.9 : x > 12 ? 0.9 : 0.15) },
                weight: { x, y in 0.3 + 0.7 * exp(-(sq(x - 12) / 50 + sq(y + 23) / 30)) + 0.15 * exp(-(sq(x + 14) / 30 + sq(y + 21) / 25)) }),
            "neck": GlowPartDef(seed: 43, box: CGRect(x: -5, y: -18, width: 14, height: 22), dens: 4, len: (0.6, 1.4),
                path: P("M-4.5,-1.5 C-3,-7 -.5,-12 2.4,-16.4 L8,-14.6 C6.6,-9.6 5.6,-4 4.6,2 C1.4,2.6 -2.6,1.2 -4.5,-1.5 Z"),
                flow: { _, _ in (-0.35, 1) }, weight: { _, y in 0.5 + 0.5 * sm(0, -14, y) }),
            "head": GlowPartDef(seed: 45, box: CGRect(x: -9, y: -8, width: 22, height: 14), dens: 5, len: (0.5, 1.1),
                path: P("M-1.6,-1 C0,-3 3,-3.6 5,-3.1 C7.6,-2.4 10,-.9 11.6,.9 C12.2,1.7 11.6,2.6 10.6,2.7 C8,3.1 5,3.9 2.6,4.6 C.4,5 -1.6,3.6 -2.2,1.4 Z M.2,-2.4 C-2.6,-5.8 -6.2,-6.6 -7.8,-5.8 C-5.8,-3.8 -2.8,-1.8 .2,-1.2 Z"),
                flow: { x, y in y < -2 && x < 0 ? (-1, -0.4) : (-1, 0.2) }, weight: { x, y in 0.5 + 0.5 * exp(-(sq(x - 4) / 16 + y * y / 8)) },
                custom: { k in k.line(k.ax, [CGPoint(x: 5.2, y: -0.9), CGPoint(x: 6.3, y: -0.6)], 0.5, 0.8); k.line(k.ax, [CGPoint(x: 11.1, y: 1.6), CGPoint(x: 11.2, y: 1.7)], 0.8, 0.8) }),
            "fu": legSeg(8.6, 4.2, 1.6, 71, up: 2.6), "fl": legSeg(7.6, 1.8, 1.1, 72, up: 1.4, bright: 0.3),
            "hu": legSeg(8.4, 6, 1.8, 73, up: 3, bulge: 1.4), "hl": legSeg(9.4, 2, 1.1, 74, up: 1.4, bright: 0.3),
            "paw": GlowPartDef(seed: 75, box: CGRect(x: -1.2, y: -1.8, width: 3.4, height: 2.6), dens: 7, len: (0.25, 0.5),
                path: P("M-.7,-1.4 L.9,-1.4 L1.7,.3 L-.8,.3 Z"), flow: { _, _ in (0, 1) }, weight: { _, _ in 1 }),
            "antlers": GlowPartDef(seed: 47, box: CGRect(x: -9, y: -31, width: 17, height: 30), dens: 0,
                mask: { x in
                    x.setLineWidth(1.6); x.setLineCap(.round)
                    for (pts, _) in antler { x.addLines(between: pts); x.strokePath() }
                },
                custom: { k in
                    for (pts, far) in antler {
                        let w = far ? 0.8 : 1, al = far ? 0.5 : 1.0
                        k.line(k.nx, pts, w, al)
                        // Волоски света вдоль ветвей.
                        for i in 0..<(pts.count - 1) {
                            let p0 = pts[i], p1 = pts[i + 1], L = hypot(p1.x - p0.x, p1.y - p0.y), ux = (p1.x - p0.x) / L, uy = (p1.y - p0.y) / L
                            for j in 0..<Int((L * 7).rounded(.up)) {
                                let t = k.rnd.next(), x = p0.x + (p1.x - p0.x) * t + (k.rnd.next() - 0.5) * 0.7, y = p0.y + (p1.y - p0.y) * t + (k.rnd.next() - 0.5) * 0.7
                                let l = 0.6 + k.rnd.next() * 1.2
                                k.line(j & 1 == 1 ? k.ax : k.bx, [CGPoint(x: x, y: y), CGPoint(x: x + ux * l + (k.rnd.next() - 0.5) * 0.4, y: y + uy * l + (k.rnd.next() - 0.5) * 0.4)], 0.2, 0.5 * al)
                            }
                        }
                    }
                }),
        ]
        case .owl:
            let flyWing = CGMutablePath()
            flyWing.addPath(P("M3,.5 C4.5,-5 4,-10.5 2,-15 L-8.5,-13.5 L-10,-11.4 L-9,-10.6 L-10.4,-8.6 L-9.2,-7.8 L-10.2,-5.6 L-8.8,-4.8 L-9.2,-2.6 L-7,-.5 C-4,.8 0,.8 3,.5 Z"))
            for (b, t) in owlPrim {
                let dx = t.x - b.x, dy = t.y - b.y, L = hypot(dx, dy), nx = -dy / L, ny = dx / L, w = 1.75
                let f = CGMutablePath()
                f.move(to: CGPoint(x: b.x - nx * w, y: b.y - ny * w))
                f.addQuadCurve(to: t, control: CGPoint(x: b.x + dx * 0.55 - nx * w * 1.3, y: b.y + dy * 0.55 - ny * w * 1.3))
                f.addQuadCurve(to: CGPoint(x: b.x + nx * w, y: b.y + ny * w), control: CGPoint(x: b.x + dx * 0.55 + nx * w * 1.3, y: b.y + dy * 0.55 + ny * w * 1.3))
                f.closeSubpath()
                flyWing.addPath(f)
            }
            return [
            "body": GlowPartDef(seed: 51, box: CGRect(x: -11, y: -22, width: 22, height: 24), dens: 4, len: (0.6, 1.3),
                path: P("M0,-21 C7,-21 10.5,-15 10.5,-9 C10.5,-3 7,1 0,1 C-7,1 -10.5,-3 -10.5,-9 C-10.5,-15 -7,-21 0,-21 Z"),
                flow: { x, _ in (x * 0.07, 1) }, weight: { x, y in 0.35 + 0.65 * exp(-(x * x / 40 + sq(y + 14) / 30)) },
                custom: { k in
                    for (cx, cy) in [(-3.0, -12.0), (2.5, -12.5), (-0.5, -9), (-4, -6.5), (3, -6.5), (-0.5, -4)] {
                        k.line(k.ax, [CGPoint(x: cx - 1.1, y: cy - 0.5), CGPoint(x: cx, y: cy + 0.4), CGPoint(x: cx + 1.1, y: cy - 0.5)], 0.35, 0.45)
                    }
                }),
            "wing": GlowPartDef(seed: 53, box: CGRect(x: 4, y: -19, width: 9, height: 24), dens: 4.4, len: (0.6, 1.4),
                path: P("M6.2,-17.5 C10.4,-15.6 11.9,-10 11.4,-4 C11.1,-1 10.3,1.6 8.8,3.6 L8.2,1.6 L7.2,3.8 L6.6,1.4 L5.6,3.2 C5.1,-2.4 5,-11.6 6.2,-17.5 Z"),
                flow: { _, _ in (0.08, 1) }, weight: { _, y in 0.45 + 0.55 * sm(-14, 2, y) },
                custom: { k in
                    k.line(k.ax, [CGPoint(x: 9.6, y: -6), CGPoint(x: 8.8, y: 3.6)], 0.45, 0.8)
                    k.line(k.ax, [CGPoint(x: 8.4, y: -5), CGPoint(x: 7.2, y: 3.8)], 0.45, 0.8)
                    k.line(k.ax, [CGPoint(x: 7, y: -4), CGPoint(x: 5.6, y: 3.2)], 0.45, 0.7)
                    for yy in [-13.0, -9.5] {
                        k.line(k.ax, [CGPoint(x: 6.4, y: yy), CGPoint(x: 7.6, y: yy + 1), CGPoint(x: 8.8, y: yy + 0.3), CGPoint(x: 10, y: yy + 1.2), CGPoint(x: 10.9, y: yy + 0.4)], 0.35, 0.45)
                    }
                }),
            "head": GlowPartDef(seed: 55, box: CGRect(x: -11, y: -33, width: 22, height: 16), dens: 5, len: (0.5, 1.1),
                path: P("M0,-32.5 C8.5,-32.5 10.5,-27 10,-23.5 C9.5,-19.5 5,-17.5 0,-17.5 C-5,-17.5 -9.5,-19.5 -10,-23.5 C-10.5,-27 -8.5,-32.5 0,-32.5 Z"),
                flow: { x, y in
                    for ex in [-3.8, 3.8] { let dx = x - ex, dy = y + 24.6; if dx * dx + dy * dy < 21 { return (dx, dy) } }
                    return (x * 0.6, y + 25)
                },
                weight: { x, y in
                    var w = 0.35
                    for ex in [-3.8, 3.8] { let r = hypot(x - ex, y + 24.6); w += 0.45 * exp(-sq(r - 4.2) / 1.2) }
                    return w
                },
                custom: { k in
                    for s in [-1.0, 1.0] {
                        let pts = (0...14).map { i -> CGPoint in
                            let a = (s > 0 ? -0.15 : Double.pi + 0.15) + s * (-Double(i) / 14) * 3.4
                            return CGPoint(x: s * 3.8 + cos(a) * 4.6, y: -24.6 + sin(a) * 4.6)
                        }
                        k.line(k.ax, pts, 0.5, 0.9)
                    }
                    k.line(k.ax, [CGPoint(x: -1.6, y: -27.8), CGPoint(x: 0, y: -25.6), CGPoint(x: 1.6, y: -27.8)], 0.4, 0.5)
                }),
            "flyWing": GlowPartDef(seed: 59, box: CGRect(x: -17, y: -30, width: 23, height: 33), dens: 3, len: (0.7, 1.6), path: flyWing,
                flow: { x, y in (x * 0.5, y) }, weight: { _, y in 0.4 + 0.6 * sm(-4, -22, y) },
                custom: { k in
                    for (b, t) in owlPrim { k.line(k.ax, [b, t], 0.55, 1); k.line(k.bx, [b, t], 0.55, 1) }
                    for yy in [-4.0, -8.5, -12] {
                        k.line(k.ax, [CGPoint(x: 2.6, y: yy), CGPoint(x: 0, y: yy + 0.8), CGPoint(x: -3, y: yy + 0.2), CGPoint(x: -6, y: yy + 0.9), CGPoint(x: -8.6, y: yy + 0.3)], 0.32, 0.45)
                    }
                }),
            ]
        }
    }
}
