import CoreGraphics
import XCTest
@testable import MUWinter

/// Крупные кропы гостей: каждый зверь отдельно, в нескольких позах, светлая и тёмная темы.
/// PNG — `winter-mac-crop-<зверь>-<тема>.png` в `MU_WINTER_SHOTS`. С полноэкранного кадра зверей не разглядеть.
final class WinterGuestCropTests: XCTestCase {
    /// Единица макета → pt в кропе (в сцене ≈ 1.35–1.6).
    static let zoom = 4.2
    static let cell = CGSize(width: 300, height: 240)
    static let groundY = 205.0

    struct Shot { let label: String; let species: GuestSpecies; let time: Double; let pose: (inout GuestPose) -> Void }

    static func render(_ shots: [Shot], dark: Bool) -> CGImage {
        let W = cell.width * Double(shots.count), H = cell.height, s = 2.0
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: Int(W * s), height: Int(H * s), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 0, y: H * s); c.scaleBy(x: s, y: -s)
        let pal = WinterPalette(dark: dark)
        let sky = CGGradient(colorsSpace: space, colors: (dark ? [rgb(0x16233B), rgb(0x2A3D5E)] : [rgb(0xB9CCE3), rgb(0xDCE6F1)]) as CFArray, locations: [0, 1])!
        c.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: H), options: [])
        c.setFillColor(pal.mid); c.fill(CGRect(x: 0, y: groundY, width: W, height: H - groundY))
        c.setFillColor(pal.top); c.fill(CGRect(x: 0, y: groundY, width: W, height: 3))
        for (i, shot) in shots.enumerated() {
            var g = WinterGuest(id: i + 1, species: shot.species, segment: .stand(start: 0, until: 10, flap: false), leaveAt: 1000)
            g.pose.dir = 1
            shot.pose(&g.pose)
            c.saveGState()
            c.clip(to: CGRect(x: cell.width * Double(i), y: 0, width: cell.width, height: H))
            c.translateBy(x: cell.width * (Double(i) + 0.5), y: groundY + 1)
            c.scaleBy(x: zoom, y: zoom)
            GuestPainter.draw(c, g, time: shot.time, pal: pal, gust: 0, calm: false)
            c.restoreGState()
            if i > 0 {
                c.setStrokeColor(CGColor(gray: dark ? 1 : 0, alpha: 0.12)); c.setLineWidth(1)
                c.move(to: CGPoint(x: cell.width * Double(i), y: 0)); c.addLine(to: CGPoint(x: cell.width * Double(i), y: H)); c.strokePath()
            }
        }
        return c.makeImage()!
    }

    static let sets: [(String, [Shot])] = [
        ("fox", [
            Shot(label: "стоит", species: .fox, time: 2.0) { $0.mode = .stand; $0.gaze = 0.4 },
            Shot(label: "идёт 1", species: .fox, time: 2.0) { $0.mode = .walk; $0.ph = 0.6 },
            Shot(label: "идёт 2", species: .fox, time: 2.0) { $0.mode = .walk; $0.ph = 2.2 },
            Shot(label: "мышкует", species: .fox, time: 2.0) { $0.mode = .pounce; $0.lift = 9; $0.tilt = 0.25 },
        ]),
        ("hare", [
            Shot(label: "сидит", species: .hare, time: 1.0) { $0.mode = .stand; $0.twitch = 0.5 },
            Shot(label: "прыжок вверх", species: .hare, time: 1.0) { $0.mode = .hop; $0.lift = 8 },
            Shot(label: "приземлился", species: .hare, time: 1.0) { $0.mode = .hop; $0.lift = 2 },
        ]),
        ("bullfinch", [
            Shot(label: "самец", species: .bullfinchMale, time: 1.0) { $0.mode = .perch },
            Shot(label: "самка", species: .bullfinchFemale, time: 1.0) { $0.mode = .perch; $0.tilt = 0.15 },
            Shot(label: "клюёт", species: .bullfinchMale, time: 1.0) { $0.mode = .perch; $0.peck = 0.6 },
            Shot(label: "летит", species: .bullfinchMale, time: 1.0) { $0.mode = .fly; $0.wing = 0.9; $0.folded = false },
        ]),
        ("penguin", [
            Shot(label: "стоит", species: .penguin, time: 1.0) { $0.mode = .stand },
            Shot(label: "идёт", species: .penguin, time: 1.0) { $0.mode = .walk; $0.ph = 1.2 },
            Shot(label: "хлопает", species: .penguin, time: 1.0) { $0.mode = .stand; $0.flap = 0.8; $0.tilt = 0.2 },
        ]),
    ]

    func testCrops() {
        for (name, shots) in Self.sets {
            for dark in [false, true] {
                let img = Self.render(shots, dark: dark)
                WinterStage.write(img, name: "winter-mac-crop-\(name)-\(dark ? "dark" : "light")")
                XCTAssertGreaterThan(img.width, 0)
            }
        }
    }
}
