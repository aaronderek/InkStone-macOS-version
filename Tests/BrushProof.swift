import AppKit

/// A pressure/tilt calibration sheet made entirely with the production paint path.
func makeBrushProof(_ studio: Studio) {
    let g = studio.engine.gpu
    let e = Engine(g, width: 3000, height: 4000)
    func line(_ pts: [CGPoint], _ s: BrushSettings, pressure: (Double) -> Float, tilt: V2, time: Double = 1.6) {
        let measures = zip(pts, pts.dropFirst()).map { $0.distance($1) }
        let len = measures.reduce(0, +)
        _ = e.beginStroke(s, .brush)
        var sampler = StrokeSampler(s, .brush)
        var dabs = [Dab]()
        var walk: CGFloat = 0
        for (i, p) in pts.enumerated() {
            if i > 0 { walk += measures[i - 1] }
            let f = Double(walk / max(1, len))
            dabs.append(contentsOf: sampler.input(Sample(point: p, pressure: pressure(f), tilt: tilt, time: f * time)))
            if dabs.count > 62 {
                e.paint(dabs)
                dabs.removeAll(keepingCapacity: true)
            }
        }
        dabs.append(contentsOf: sampler.finish())
        e.paint(dabs)
        e.endStroke()
    }
    let inks = [0x354e58, 0xba6d54, 0x344c64, 0x628078, 0x484547]
    for (i, brush) in Brush.allCases.enumerated() {
        if i > 0 { e.add(.paint) }
        e.doc.layers[e.doc.active]!.info.name = brush.title
        var s = BrushSettings()
        s.brush = brush
        s.size = [106, 230, 98, 146, 27][i]
        s.color = InkColor(hex: inks[i])
        let points = (0...230).map { j -> CGPoint in
            let t = Double(j) / 230
            return CGPoint(
                x: 370 + 2210 * t,
                y: 540 + Double(i) * 470 - 146 * sin(t * 6.0 - 0.32) * sin(.pi * t) + 78 * sin(2.25 * t + Double.pi))
        }
        line(
            points, s, pressure: { Float(0.025 + 0.97 * pow(sin(Double.pi * $0), 0.78)) },
            tilt: i == 4 ? V2(0.57, 0.16) : V2(0.1, 0.05), time: i == 1 ? 9.0 : 2)
    }
    e.add(.paint)
    e.doc.layers[e.doc.active]!.info.name = "颜料混色"
    for (i, base) in [0xf1c64a, 0xcb4b62].enumerated() {
        var s = BrushSettings()
        s.brush = .bristle
        s.size = 230
        s.color = InkColor(hex: base)
        let cx = Double(i) * 1170 + 908
        for pass in 0..<3 {
            let px = Double(pass)
            let pts = (0...64).map { j in
                let t = Double(j) / 64
                return CGPoint(x: cx - 450 + t * 740, y: 3125 + px * 70 - 130 * sin(t * 2.6))
            }
            line(pts, s, pressure: { 0.35 + 0.62 * Float(sin(Double.pi * $0)) }, tilt: V2(0.32, 0.1))
        }
        s.size = 193
        s.color = InkColor(hex: 0x325aca)
        s.brush = .nineteen
        s.opacity = 0.82
        for pass in 0..<2 {
            let pts = (0...80).map { j in
                let t = Double(j) / 80
                return CGPoint(x: cx - 165 + t * 630, y: 3150 + Double(pass) * 98 + 132 * sin(t * 2.4 - 0.3))
            }
            line(pts, s, pressure: { 0.4 + 0.55 * Float(sin(Double.pi * $0)) }, tilt: .zero)
        }
    }
    studio.sourceName = "笔触与混色"
    studio.engine.replace(e.doc)
    studio.setColor(InkColor(hex: 0x325aca))
    studio.stage.fit()
}
