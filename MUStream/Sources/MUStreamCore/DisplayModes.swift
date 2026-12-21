/// Режим екрана на час сеансу на весь екран. macOS у режимі «Більше місця» малює в буфер 3420×2224 і стискає його до
/// панелі 2560×1664: потік 2560×1664 тоді розтягується, а потім стискається — текст м’якшає. Moonlight на весь екран
/// перемикає екран у рідний режим і малює 1:1; так само й тут. Без системи: лише вибір режиму.
public enum DisplayModes {
    public struct Mode: Equatable, Sendable {
        /// `ioDisplayModeID`.
        public var id: Int32
        /// Точки.
        public var width, height: Int
        public var pixelWidth, pixelHeight: Int
        public var refresh: Double
        public init(id: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refresh: Double) {
            (self.id, self.width, self.height, self.pixelWidth, self.pixelHeight, self.refresh) = (id, width, height, pixelWidth, pixelHeight, refresh)
        }
        var isHiDPI: Bool { pixelWidth == width * 2 && pixelHeight == height * 2 }
    }

    /// Режим, у якому пікселі екрана — це пікселі потоку. nil — міняти нічого не треба (уже 1:1) або такого режиму немає
    /// (роздільність, яку вибрала людина, лишається її рішенням: тоді картинка масштабується, і це видно на панелі).
    /// HiDPI (Retina, панель сеансу звичного розміру) — перший; частота — та сама, інакше найвища.
    public static func pick(current: Mode, modes: [Mode], stream: (width: Int, height: Int)) -> Mode? {
        guard current.pixelWidth != stream.width || current.pixelHeight != stream.height else { return nil }
        // Лише рідна панель — найбільший режим 1x (у масштабованих HiDPI буфер буває більшим за панель): 1920×1080 на
        // 4K-моніторі — не 1:1 (панель однаково масштабує), а вікна Mac перевпорядкувалися б даремно.
        if let native = modes.filter({ $0.pixelWidth == $0.width }).map({ $0.pixelWidth * $0.pixelHeight }).max(),
           stream.width * stream.height != native { return nil }
        let fits = modes.filter { $0.pixelWidth == stream.width && $0.pixelHeight == stream.height && ($0.isHiDPI || $0.pixelWidth == $0.width) }
        return fits.max { a, b in
            (a.isHiDPI ? 1 : 0, a.refresh == current.refresh ? 1 : 0, a.refresh) < (b.isHiDPI ? 1 : 0, b.refresh == current.refresh ? 1 : 0, b.refresh)
        }
    }
}
