import CoreGraphics
import Foundation

/// The colour grade of a colour film, as a function from one colour to another:
/// per-channel curves (the RGB curves graders bend: lift green in the highlights, pull
/// blue down…), a shift of blues toward aqua or navy, saturation, and split toning
/// (a colour for the shadows, another for the highlights).
///
/// `FilmLook` bakes this into a small 3D lookup table (a colour cube) whenever the film's
/// settings change, so the live view and the photo run the same grade on the GPU. The
/// grade itself is a handful of numbers, so a film's share link stays short.
///
/// Works on gamma-encoded values (0...1), after the film's tone curve.
struct ColorGrade: Hashable {
    /// 0 = black & white, 1 = as shot, up to 1.6.
    var saturation: Double = 1
    /// Shadow and highlight colours as hues (0...1 around the colour wheel), and how
    /// strongly each tints its end of the tonal range (0...1).
    var shadowHue: Double = 0.58
    var shadowAmount: Double = 0
    var highlightHue: Double = 0.1
    var highlightAmount: Double = 0
    /// Blues toward aqua (+) or navy (-), -1...1.
    var aqua: Double = 0
    /// Colour unity, 0...1: hues near `unifyHue` are pulled toward it and colours far
    /// from it are muted, so a whole frame sits in one colour family (earthy tans, say,
    /// with slate skies). Greys and whites stay clean.
    var unify: Double = 0
    var unifyHue: Double = 0.11
    /// Per-channel curve bends, -1...1: how far each channel is lifted (+) or lowered (-)
    /// in its shadows (a third of the way up) and its highlights (two thirds up). Black
    /// and white stay put.
    var redShadows: Double = 0, redHighlights: Double = 0
    var greenShadows: Double = 0, greenHighlights: Double = 0
    var blueShadows: Double = 0, blueHighlights: Double = 0
    /// A look fitted to reference photos (see `ColorLook`), run before everything above.
    var look = ColorLook()

    /// Leaves every colour as it is.
    var isIdentity: Bool {
        saturation == 1 && shadowAmount == 0 && highlightAmount == 0 && aqua == 0 && unify == 0
            && redShadows == 0 && redHighlights == 0 && greenShadows == 0
            && greenHighlights == 0 && blueShadows == 0 && blueHighlights == 0 && look.isIdentity
    }

    /// How far a full curve bend moves a channel at its peak.
    static let curveReach = 0.08
    /// How far full split toning moves a colour toward its tint.
    static let toneReach = 0.3

    /// Grade one colour (each channel 0...1).
    func map(_ r0: Double, _ g0: Double, _ b0: Double) -> (Double, Double, Double) {
        // 0. The fitted look, if the film has one.
        let (r1, g1, b1) = look.isIdentity ? (r0, g0, b0) : look.map(r0, g0, b0)

        // 1. Per-channel curves: bumps peaking at 1/3 and 2/3 that are zero at 0 and 1.
        func bend(_ x: Double, _ low: Double, _ high: Double) -> Double {
            let lowWeight = 6.75 * x * (1 - x) * (1 - x)
            let highWeight = 6.75 * x * x * (1 - x)
            return clamp(x + Self.curveReach * (low * lowWeight + high * highWeight))
        }
        var r = bend(r1, redShadows, redHighlights)
        var g = bend(g1, greenShadows, greenHighlights)
        var b = bend(b1, blueShadows, blueHighlights)

        // 2. Blues toward aqua or navy: a hue shift that only touches blue-ish colours.
        if aqua != 0 {
            var (h, s, v) = Self.hsv(r, g, b)
            if s > 0.02 {
                let distance = abs(Self.hueDistance(h, 0.6))     // 0.6 = 216°, sky blue
                let weight = max(0, 1 - distance / 0.14)
                h = (h - aqua * 0.045 * weight * weight).truncatingRemainder(dividingBy: 1)
                if h < 0 { h += 1 }
                (r, g, b) = Self.rgb(h, s, v)
            }
        }

        // 2b. Unity: pull nearby hues toward one, mute the far ones (they're not rotated,
        //     which would sweep a blue sky through green), and keep brightness.
        if unify > 0 {
            let (h, s, v) = Self.hsv(r, g, b)
            if s > 0.01 {
                let before = Self.luma(r, g, b)
                let d = Self.hueDistance(h, unifyHue), ad = abs(d)
                let near = max(0, 1 - ad / 0.25)               // within 90°
                let far = min(max((ad - 0.08) / 0.3, 0), 1)    // beyond ~30°
                var h2 = (h - d * unify * 0.6 * near).truncatingRemainder(dividingBy: 1)
                if h2 < 0 { h2 += 1 }
                (r, g, b) = Self.rgb(h2, s * (1 - unify * 0.85 * far), v)
                let shift = before - Self.luma(r, g, b)
                r = clamp(r + shift); g = clamp(g + shift); b = clamp(b + shift)
            }
        }

        // 3. Saturation around luminance.
        let y = Self.luma(r, g, b)
        if saturation != 1 {
            r = clamp(y + saturation * (r - y))
            g = clamp(y + saturation * (g - y))
            b = clamp(y + saturation * (b - y))
        }

        // 4. Split toning: shadows lean toward one hue, highlights toward another, without
        //    changing brightness (the tint's own luminance is taken out). Each reaches only
        //    its own half of the range and fades out before mid-grey, so mid-tones (and
        //    skin) keep their colour, and a dim room isn't tinted all over.
        if shadowAmount > 0 || highlightAmount > 0 {
            let s = max(0, 1 - y / 0.5), h = max(0, (y - 0.5) / 0.5)
            let shadowWeight = shadowAmount * s * s
            let highlightWeight = highlightAmount * h * h
            let st = Self.tint(shadowHue), ht = Self.tint(highlightHue)
            r = clamp(r + Self.toneReach * (shadowWeight * st.0 + highlightWeight * ht.0))
            g = clamp(g + Self.toneReach * (shadowWeight * st.1 + highlightWeight * ht.1))
            b = clamp(b + Self.toneReach * (shadowWeight * st.2 + highlightWeight * ht.2))
        }
        return (r, g, b)
    }

    /// The grade as colour-cube data for Core Image's CIColorCube: `size`³ RGBA floats,
    /// red changing fastest, then green, then blue.
    func cubeData(size: Int = 33) -> Data {
        var floats = [Float](repeating: 1, count: size * size * size * 4)
        let step = 1 / Double(size - 1)
        var i = 0
        for bi in 0..<size {
            for gi in 0..<size {
                for ri in 0..<size {
                    let (r, g, b) = map(Double(ri) * step, Double(gi) * step, Double(bi) * step)
                    floats[i] = Float(r); floats[i + 1] = Float(g); floats[i + 2] = Float(b)
                    i += 4
                }
            }
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // MARK: Colour helpers

    static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// A fully saturated colour of this hue, minus its own luminance: the direction to
    /// push a colour to tint it without brightening or darkening it.
    static func tint(_ hue: Double) -> (Double, Double, Double) {
        let (r, g, b) = rgb(hue, 1, 1)
        let y = luma(r, g, b)
        return (r - y, g - y, b - y)
    }

    static func hueDistance(_ a: Double, _ b: Double) -> Double {
        var d = a - b
        if d > 0.5 { d -= 1 }
        if d < -0.5 { d += 1 }
        return d
    }

    static func hsv(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
        var h = 0.0
        if d > 0 {
            if hi == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if hi == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, hi == 0 ? 0 : d / hi, hi)
    }

    static func rgb(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let c = v * s
        let hh = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let x = c * (1 - abs(hh.truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c
        let (r, g, b): (Double, Double, Double)
        switch hh {
        case ..<1: (r, g, b) = (c, x, 0)
        case ..<2: (r, g, b) = (x, c, 0)
        case ..<3: (r, g, b) = (0, c, x)
        case ..<4: (r, g, b) = (0, x, c)
        case ..<5: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return (r + m, g + m, b + m)
    }
}

private func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }

/// A colour look fitted to reference photos, worked in OKLab: a colour space where equal
/// steps look equally different, so a colour can be made lighter, darker, quieter or
/// turned without changing anything else about it. What it does, in order:
///
/// 1. A lightness curve through seven points (`tone0`...`tone6`, the lightness out at
///    `toneX`). Only lightness: colours keep their hue through it.
/// 2. Greens and warm colours turned (degrees round the colour wheel). Greys aren't.
/// 3. Colour strength that changes with lightness: one gain for the shadows, one for the
///    mid-tones, one for the light. Films that put their colour "in the light" have a low
///    shadow gain and a high light gain.
/// 4. A faint tint in the shadows and another in the light (OKLab a = green...red,
///    b = blue...yellow).
/// 5. Colours the screen can't show are brought back by lowering their colour strength
///    only, so their hue and lightness stay put.
///
/// The default leaves every colour as it is. Works on gamma-encoded sRGB (0...1), like
/// `ColorGrade`, and is baked into the same colour cube.
struct ColorLook: Hashable, Codable {
    var tone0: CGFloat = 0, tone1: CGFloat = 0.165, tone2: CGFloat = 0.36, tone3: CGFloat = 0.525
    var tone4: CGFloat = 0.695, tone5: CGFloat = 0.87, tone6: CGFloat = 1
    var shadowChroma: CGFloat = 1, midChroma: CGFloat = 1, lightChroma: CGFloat = 1
    var greenShift: CGFloat = 0, warmShift: CGFloat = 0
    var shadowA: CGFloat = 0, shadowB: CGFloat = 0, lightA: CGFloat = 0, lightB: CGFloat = 0

    /// Where the curve's seven points sit (OKLab lightness in): black, then the 2nd, 25th,
    /// 50th, 75th and 98th percentiles of a typical phone photo, then white.
    static let toneX: [Double] = [0, 0.165, 0.36, 0.525, 0.695, 0.87, 1]
    /// Hue families that get turned: centre and half-width, in degrees.
    static let greens = (centre: 105.0, width: 45.0)
    static let warms = (centre: 70.0, width: 25.0)

    var isIdentity: Bool { self == ColorLook() }

    var tones: [Double] { [tone0, tone1, tone2, tone3, tone4, tone5, tone6].map { Double($0) } }

    func map(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let lab = Self.oklab(Self.linear(r), Self.linear(g), Self.linear(b))
        var C = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        var h = atan2(lab.b, lab.a) * 180 / .pi
        if h < 0 { h += 360 }

        // 1. Lightness.
        let L = Self.curve(min(max(lab.L, 0), 1), Self.toneX, tones)

        // 2. Hue families, each weighted smoothly toward its centre and by how colourful
        //    the colour is (greys have no hue to turn).
        for (family, shift) in [(Self.greens, Double(greenShift)), (Self.warms, Double(warmShift))] where shift != 0 {
            var d = (h - family.centre).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 } else if d < -180 { d += 360 }
            var w = min(max(1 - abs(d) / family.width, 0), 1)
            w = w * w * (3 - 2 * w)
            h += shift * w * min(max(C / 0.03, 0), 1)
        }

        // 3. Colour strength by lightness.
        let gs = Double(shadowChroma), gm = Double(midChroma), gh = Double(lightChroma)
        let gain = L < 0.45
            ? gs + (gm - gs) * pow(min(max(L / 0.45, 0), 1), 1.5)
            : gm + (gh - gm) * min(max((L - 0.45) / 0.4, 0), 1)
        C *= gain

        // 4. Tints: shadows below 0.4, light above 0.5.
        let hr = h * .pi / 180
        let sw = pow(min(max(1 - L / 0.4, 0), 1), 2)
        let hw = pow(min(max((L - 0.5) / 0.45, 0), 1), 2)
        let a = C * cos(hr) + sw * Double(shadowA) + hw * Double(lightA)
        let bb = C * sin(hr) + sw * Double(shadowB) + hw * Double(lightB)

        // 5. Into range.
        let hue = atan2(bb, a)
        let chroma = Self.fit(L: L, C: (a * a + bb * bb).squareRoot(), hue: hue)
        let rgb = Self.rgbLinear(L, chroma * cos(hue), chroma * sin(hue))
        return (Self.encoded(rgb.0), Self.encoded(rgb.1), Self.encoded(rgb.2))
    }

    // MARK: Helpers

    /// Smooth curve through the points that never overshoots them (monotone cubic,
    /// harmonic-mean slopes).
    static func curve(_ x: Double, _ xs: [Double], _ ys: [Double]) -> Double {
        let n = xs.count
        var slopes = [Double](repeating: 0, count: n - 1)
        for i in 0..<n - 1 { slopes[i] = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i]) }
        var m = [Double](repeating: 0, count: n)
        m[0] = slopes[0]; m[n - 1] = slopes[n - 2]
        for i in 1..<n - 1 {
            m[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : 2 / (1 / slopes[i - 1] + 1 / slopes[i])
        }
        var i = 0
        while i < n - 2 && x >= xs[i + 1] { i += 1 }
        let dx = xs[i + 1] - xs[i], t = (x - xs[i]) / dx
        let h00 = 2 * t * t * t - 3 * t * t + 1, h10 = t * t * t - 2 * t * t + t
        let h01 = -2 * t * t * t + 3 * t * t, h11 = t * t * t - t * t
        return h00 * ys[i] + h10 * dx * m[i] + h01 * ys[i + 1] + h11 * dx * m[i + 1]
    }

    /// The largest colour strength up to `C` that the screen can show at this lightness
    /// and hue (halving the gap ten times: within 0.1%).
    static func fit(L: Double, C: Double, hue: Double) -> Double {
        func inRange(_ c: Double) -> Bool {
            let (r, g, b) = rgbLinear(L, c * cos(hue), c * sin(hue))
            let lo = -1e-4, hi = 1 + 1e-4
            return r >= lo && r <= hi && g >= lo && g <= hi && b >= lo && b <= hi
        }
        if inRange(C) { return C }
        var lo = 0.0, hi = 1.0
        for _ in 0..<10 {
            let mid = (lo + hi) / 2
            if inRange(C * mid) { lo = mid } else { hi = mid }
        }
        return C * lo
    }

    static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func encoded(_ c: Double) -> Double {
        let x = min(max(c, 0), 1)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }

    /// Linear sRGB -> OKLab (Björn Ottosson's matrices).
    static func oklab(_ r: Double, _ g: Double, _ b: Double) -> (L: Double, a: Double, b: Double) {
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// OKLab -> linear sRGB.
    static func rgbLinear(_ L: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        let l = pow3(L + 0.3963377774 * a + 0.2158037573 * b)
        let m = pow3(L - 0.1055613458 * a - 0.0638541728 * b)
        let s = pow3(L - 0.0894841775 * a - 1.2914855480 * b)
        return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    private static func pow3(_ x: Double) -> Double { x * x * x }
}
