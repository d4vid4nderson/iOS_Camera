import CoreGraphics
import Foundation

/// Share a film's whole recipe (filter, curve, toning, grain, lens, FX) as a link or QR
/// code: https://<share host>/f/<code> (opens the app, or a web page about the film for
/// people without it), or exposures://f/<code> before the share server is set up.
///
/// The code packs each setting into one byte (its position within the range the app
/// allows), plus the ISO and the name: about 32 bytes, 43 characters. That keeps the QR
/// small and easy to scan. Rounding to 1/255 of a setting's range is far finer than the
/// dials click.
///
/// Older links (exposures://film?d=…, zlib-compressed JSON) still open.
enum FilmCode {
    static let scheme = "exposures"
    /// 1: black & white films. 2: colour films (the same settings, then the colour ones).
    /// 3: colour films with STRENGTH (version 2 links open at full strength).
    /// 4: colour films with UNIFY.
    /// 5: colour films with a fitted look (`ColorLook`). Films without one still get a
    /// version 4 code, so builds from before version 5 keep opening them.
    private static let version: UInt8 = 1
    private static let colorV2: UInt8 = 2
    private static let colorV3: UInt8 = 3
    private static let colorVersion: UInt8 = 4
    private static let lookVersion: UInt8 = 5

    /// Every packed setting and the range it's packed into, in code order.
    private static let fields: [(WritableKeyPath<FilmStock, CGFloat>, ClosedRange<CGFloat>)] = [
        (\.red, -1...2), (\.green, -1...2), (\.blue, -1...2),
        (\.contrast, 0...1), (\.key, -1...1), (\.blackLift, 0...0.25), (\.whitePoint, 0.75...1),
        (\.grain, 0...1), (\.grainSize, 0.6...3), (\.vignette, 0...1.2),
        (\.toneAmount, 0...1), (\.bloom, 0...1), (\.edgeSoftness, 0...1), (\.exposure, -1...1), (\.fog, 0...1),
        (\.effectAmount, 0...1), (\.effectX, 0...1), (\.effectY, 0...1),
    ]

    /// A colour film's settings, packed after the ones above (version 2).
    private static let colorFields: [(WritableKeyPath<FilmStock, CGFloat>, ClosedRange<CGFloat>)] = [
        (\.saturation, 0...1.6), (\.warmth, -1...1), (\.tint, -1...1),
        (\.shadowHue, 0...1), (\.shadowAmount, 0...1), (\.highlightHue, 0...1), (\.highlightAmount, 0...1),
        (\.aqua, -1...1),
        (\.redShadows, -1...1), (\.redHighlights, -1...1), (\.greenShadows, -1...1),
        (\.greenHighlights, -1...1), (\.blueShadows, -1...1), (\.blueHighlights, -1...1),
        (\.halation, 0...1),
    ]

    /// Added in version 3.
    private static let v3Fields: [(WritableKeyPath<FilmStock, CGFloat>, ClosedRange<CGFloat>)] = [
        (\.strength, 0...1),
    ]

    /// Added in version 4.
    private static let v4Fields: [(WritableKeyPath<FilmStock, CGFloat>, ClosedRange<CGFloat>)] = [
        (\.unify, 0...1), (\.unifyHue, 0...1),
    ]

    /// Added in version 5: the fitted look.
    private static let v5Fields: [(WritableKeyPath<FilmStock, CGFloat>, ClosedRange<CGFloat>)] = [
        (\.look.tone0, 0...1), (\.look.tone1, 0...1), (\.look.tone2, 0...1), (\.look.tone3, 0...1),
        (\.look.tone4, 0...1), (\.look.tone5, 0...1), (\.look.tone6, 0...1),
        (\.look.shadowChroma, 0...2), (\.look.midChroma, 0...2), (\.look.lightChroma, 0...2),
        (\.look.greenShift, -45...45), (\.look.warmShift, -45...45),
        (\.look.shadowA, -0.03...0.03), (\.look.shadowB, -0.03...0.03),
        (\.look.lightA, -0.03...0.03), (\.look.lightB, -0.03...0.03),
    ]

    static func url(for film: FilmStock) -> URL? {
        let hasLook = film.color && !film.look.isIdentity
        var bytes: [UInt8] = [hasLook ? lookVersion : film.color ? colorVersion : version]
        for (path, range) in fields + (film.color ? colorFields + v3Fields + v4Fields : []) + (hasLook ? v5Fields : []) {
            let t = (film[keyPath: path] - range.lowerBound) / (range.upperBound - range.lowerBound)
            bytes.append(UInt8((min(max(t, 0), 1) * 255).rounded()))
        }
        bytes.append(UInt8(Toning.allCases.firstIndex(of: film.tone) ?? 0))
        bytes.append(UInt8(LensEffect.allCases.firstIndex(of: film.effect) ?? 0))
        let iso = UInt16(clamping: film.iso)
        bytes.append(UInt8(iso >> 8)); bytes.append(UInt8(iso & 0xFF))
        bytes.append(contentsOf: Array(FilmLibrary.cleanName(film.name).utf8))
        let code = base64url(Data(bytes))
        if let base = ShareLinks.base { return base.appendingPathComponent("f").appendingPathComponent(code) }
        return URL(string: "\(scheme)://f/\(code)")
    }

    /// The film in a shared link, ready to save as one of the user's own. nil if the link
    /// isn't a film link or is damaged.
    static func film(from url: URL, webHost: String = ShareLinks.host) -> FilmStock? {
        var film: FilmStock?
        if url.scheme == scheme, url.host == "f" {
            film = unpack(String(url.path.dropFirst()))
        } else if url.scheme == scheme, url.host == "film" {
            film = legacy(url)
        } else if url.scheme == "https", !webHost.isEmpty, url.host == webHost {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count == 2, parts[0] == "f" { film = unpack(parts[1]) }
        }
        guard var received = film else { return nil }
        received.id = FilmStock.customPrefix + UUID().uuidString
        received.name = FilmLibrary.cleanName(received.name)
        received.blurb = "Shared with you"
        return received
    }

    private static func unpack(_ code: String) -> FilmStock? {
        guard let data = data(base64url: code) else { return nil }
        let bytes = [UInt8](data)
        guard let first = bytes.first, [version, colorV2, colorV3, colorVersion, lookVersion].contains(first) else { return nil }
        let isColor = first != version
        let extra: [(WritableKeyPath<FilmStock, CGFloat>, ClosedRange<CGFloat>)]
        switch first {
        case lookVersion: extra = colorFields + v3Fields + v4Fields + v5Fields
        case colorVersion: extra = colorFields + v3Fields + v4Fields
        case colorV3: extra = colorFields + v3Fields
        case colorV2: extra = colorFields
        default: extra = []
        }
        let packed = fields + extra
        let fixed = 1 + packed.count + 2 + 2
        guard bytes.count >= fixed else { return nil }
        var film = FilmStock.classic400
        film.color = isColor
        film.strength = 1
        film.unify = 0
        for (i, (path, range)) in packed.enumerated() {
            let t = CGFloat(bytes[1 + i]) / 255
            film[keyPath: path] = range.lowerBound + t * (range.upperBound - range.lowerBound)
        }
        var at = 1 + packed.count
        let tones = Toning.allCases, effects = LensEffect.allCases
        guard Int(bytes[at]) < tones.count, Int(bytes[at + 1]) < effects.count else { return nil }
        film.tone = tones[Int(bytes[at])]
        film.effect = effects[Int(bytes[at + 1])]
        at += 2
        film.iso = Int(bytes[at]) << 8 | Int(bytes[at + 1])
        at += 2
        guard let name = String(bytes: bytes[at...], encoding: .utf8) else { return nil }
        film.name = name
        return film
    }

    /// Links made by the first build that had film sharing.
    private static func legacy(_ url: URL) -> FilmStock? {
        guard let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "d" })?.value,
              let packed = data(base64url: code),
              let json = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(FilmStock.self, from: json)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64url string: String) -> Data? {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}
