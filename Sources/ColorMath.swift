import Foundation

struct HSLColor: Equatable {
    var h: Float
    var s: Float
    var l: Float
}

struct LABColor: Equatable {
    var l: Float
    var a: Float
    var b: Float
}

struct HSVColor: Equatable {
    var h: Float
    var s: Float
    var v: Float
}

extension InkColor {
    private static let d65Xn: Float = 0.95047
    private static let d65Yn: Float = 1.0
    private static let d65Zn: Float = 1.08883
    private static let labEpsilon: Float = 216.0 / 24389.0
    private static let labKappa: Float = 24389.0 / 27.0

    @inline(__always)
    static func sRGBToLinear(_ c: Float) -> Float {
        let v = clamp(c, 0, 1)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func linearToSRGB(_ c: Float) -> Float {
        let v = clamp(c, 0, 1)
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1.0 / 2.4) - 0.055
    }

    var lab: LABColor {
        let lr = InkColor.sRGBToLinear(r)
        let lg = InkColor.sRGBToLinear(g)
        let lb = InkColor.sRGBToLinear(b)

        let x = 0.4124564 * lr + 0.3575761 * lg + 0.1804375 * lb
        let y = 0.2126729 * lr + 0.7151522 * lg + 0.0721750 * lb
        let z = 0.0193339 * lr + 0.1191920 * lg + 0.9503041 * lb

        @inline(__always)
        func labF(_ t: Float) -> Float {
            t > InkColor.labEpsilon ? cbrtf(t) : (InkColor.labKappa * t + 16.0) / 116.0
        }

        let fx = labF(x / InkColor.d65Xn)
        let fy = labF(y / InkColor.d65Yn)
        let fz = labF(z / InkColor.d65Zn)

        return LABColor(
            l: clamp(116.0 * fy - 16.0, 0, 100),
            a: 500.0 * (fx - fy),
            b: 200.0 * (fy - fz)
        )
    }

    static func fromLAB(_ lab: LABColor, inGamut: inout Bool) -> InkColor {
        let fy = (lab.l + 16.0) / 116.0
        let fx = lab.a / 500.0 + fy
        let fz = fy - lab.b / 200.0

        let fx3 = fx * fx * fx
        let fz3 = fz * fz * fz

        let xr = fx3 > labEpsilon ? fx3 : (116.0 * fx - 16.0) / labKappa
        let yr = lab.l > (labKappa * labEpsilon) ? fy * fy * fy : lab.l / labKappa
        let zr = fz3 > labEpsilon ? fz3 : (116.0 * fz - 16.0) / labKappa

        let x = xr * d65Xn
        let y = yr * d65Yn
        let z = zr * d65Zn

        let lr = 3.2404542 * x - 1.5371385 * y - 0.4985314 * z
        let lg = -0.9692660 * x + 1.8760108 * y + 0.0415560 * z
        let lb = 0.0556434 * x - 0.2040259 * y + 1.0572252 * z

        inGamut = lr >= -0.0005 && lr <= 1.0005
            && lg >= -0.0005 && lg <= 1.0005
            && lb >= -0.0005 && lb <= 1.0005

        return InkColor(
            linearToSRGB(lr),
            linearToSRGB(lg),
            linearToSRGB(lb)
        )
    }

    init(lab: LABColor) {
        var inGamut = false
        self = InkColor.fromLAB(lab, inGamut: &inGamut)
    }

    var hsl: HSLColor {
        let r = clamp(self.r, 0, 1)
        let g = clamp(self.g, 0, 1)
        let b = clamp(self.b, 0, 1)
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        let l = (maxC + minC) * 0.5
        var h: Float = 0
        var s: Float = 0
        if delta > 1e-6 {
            s = l > 0.5 ? delta / max(1e-6, 2.0 - maxC - minC) : delta / max(1e-6, maxC + minC)
            if maxC == r {
                h = (g - b) / delta + (g < b ? 6.0 : 0.0)
            } else if maxC == g {
                h = (b - r) / delta + 2.0
            } else {
                h = (r - g) / delta + 4.0
            }
            h *= 60.0
        }
        return HSLColor(h: clamp(h, 0, 360), s: clamp(s * 100.0, 0, 100), l: clamp(l * 100.0, 0, 100))
    }

    init(hsl: HSLColor) {
        var h = hsl.h.truncatingRemainder(dividingBy: 360.0)
        if h < 0 { h += 360.0 }
        let s = clamp(hsl.s, 0, 100) / 100.0
        let l = clamp(hsl.l, 0, 100) / 100.0
        if s <= 1e-6 {
            self.init(l, l, l)
            return
        }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        let hk = h / 360.0

        @inline(__always)
        func hueToChannel(_ tIn: Float) -> Float {
            var t = tIn
            if t < 0 { t += 1.0 }
            if t > 1 { t -= 1.0 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }

        self.init(hueToChannel(hk + 1.0 / 3.0), hueToChannel(hk), hueToChannel(hk - 1.0 / 3.0))
    }

    var hsv: HSVColor {
        let r = clamp(self.r, 0, 1)
        let g = clamp(self.g, 0, 1)
        let b = clamp(self.b, 0, 1)
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        let v = maxC
        let s = maxC > 1e-6 ? delta / maxC : 0
        var h: Float = 0
        if delta > 1e-6 {
            if maxC == r {
                h = (g - b) / delta + (g < b ? 6.0 : 0.0)
            } else if maxC == g {
                h = (b - r) / delta + 2.0
            } else {
                h = (r - g) / delta + 4.0
            }
            h /= 6.0
        }
        return HSVColor(h: clamp(h, 0, 1), s: clamp(s, 0, 1), v: clamp(v, 0, 1))
    }

    init(hsv: HSVColor) {
        var h = hsv.h.truncatingRemainder(dividingBy: 1.0)
        if h < 0 { h += 1.0 }
        let s = clamp(hsv.s, 0, 1)
        let v = clamp(hsv.v, 0, 1)
        if s <= 1e-6 {
            self.init(v, v, v)
            return
        }
        let h6 = h * 6.0
        let sector = Int(floor(h6)) % 6
        let f = h6 - floor(h6)
        let p = v * (1.0 - s)
        let q = v * (1.0 - s * f)
        let t = v * (1.0 - s * (1.0 - f))
        switch sector {
        case 0: self.init(v, t, p)
        case 1: self.init(q, v, p)
        case 2: self.init(p, v, t)
        case 3: self.init(p, q, v)
        case 4: self.init(t, p, v)
        default: self.init(v, p, q)
        }
    }

    init?(hexString: String) {
        let trimmed = hexString
            .trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespacesAndNewlines))
        if trimmed.count == 6, let value = Int(trimmed, radix: 16) {
            self.init(hex: value)
            return
        }
        if trimmed.count == 3, let short = Int(trimmed, radix: 16) {
            let r = (short >> 8) & 0xF
            let g = (short >> 4) & 0xF
            let b = short & 0xF
            self.init(hex: (r << 20) | (r << 16) | (g << 12) | (g << 8) | (b << 4) | b)
            return
        }
        return nil
    }
}
