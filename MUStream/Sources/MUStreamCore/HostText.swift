import Foundation

/// Текст, який надіслав ПК: він потрапляє у вікно й журнал, тож без переведень рядка, керівних і невидимих символів та з межею довжини.
enum HostText {
    static func clean(_ text: String, max: Int) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(max) {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: out.append(" ")
            default: out.append(scalar)
            }
        }
        return String(out).trimmingCharacters(in: .whitespaces)
    }

    /// Версія Sunshine на зразок `7.1.431.-1`: до чотирьох чисел. Її розбирає бібліотека на C.
    static func isVersion(_ text: String) -> Bool { text.count <= 40 && text.wholeMatch(of: #/-?[0-9]{1,9}(\.-?[0-9]{1,9}){0,3}/#) != nil }

    /// `rtsp://` або `rtspenc://`, адреса й порт — і нічого, що могло б потрапити в заголовки RTSP.
    static func isSessionURL(_ text: String) -> Bool { text.count <= 200 && text.wholeMatch(of: #/rtsp(enc)?://[A-Za-z0-9.:_%\[\]\-]+/?/#) != nil }
}
