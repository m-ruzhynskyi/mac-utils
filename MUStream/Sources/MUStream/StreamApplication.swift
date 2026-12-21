import AppKit

/// Клавіатура, поки впереді вікно сеансу, іде у вікно раніше за меню: інакше ⌘Q закрив би програму, а відпускання клавіш
/// із натиснутою ⌘ macOS вікну не віддає взагалі (звідси «залиплі» клавіші).
@objc(StreamApplication)
final class StreamApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if [.keyDown, .keyUp, .flagsChanged].contains(event.type), let window = keyWindow as? StreamWindow, window.handleKey(event) { return }
        super.sendEvent(event)
    }
}
