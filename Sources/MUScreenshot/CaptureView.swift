import AppKit
import SwiftUI
import Carbon.HIToolbox
import CoreImage
import MUCore
import MUDesign

/// Полноэкранное окно с «замороженным» снимком одного монитора. Неактивирующая панель: становится ключевой, не активируя
/// Mac Utils, — активация фонового приложения поверх полноэкранной программы (Moonlight) уводит с её Space на рабочий стол,
/// и он мелькал. Оверлей остаётся на текущем Space (в том числе полноэкранном) над этой программой.
@MainActor
package final class CaptureWindow: NSPanel {
    package private(set) var captureView: CaptureView!

    package static let styles: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
    package static let collection: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    package static let overlayLevel: NSWindow.Level = .screenSaver

    package static func make(shot: ScreenShot, snapFrames: [CGRect], mode: ScreenshotService.Mode) -> CaptureWindow {
        let frame = shot.screen.frame
        let local = snapFrames.compactMap { rect -> CGRect? in
            let visible = rect.intersection(frame)
            guard !visible.isNull, visible.width > 40, visible.height > 40 else { return nil }
            return visible.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        let view = CaptureView(frame: NSRect(origin: .zero, size: frame.size),
                               image: shot.image, snapRects: local, mode: mode)
        let window = CaptureWindow(contentRect: frame, styleMask: styles, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.level = overlayLevel
        // Панель по умолчанию прячется, когда приложение неактивно, и становится ключевой только ради полей ввода.
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = collection
        window.contentView = view
        window.captureView = view
        window.makeFirstResponder(view)
        return window
    }

    package override var canBecomeKey: Bool { true }
    package override var canBecomeMain: Bool { true }
}

/// Выделение области, «прилипание» к окнам и разметка.
@MainActor
package final class CaptureView: NSView, NSTextFieldDelegate {
    package static let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen,
                                     .systemBlue, .systemPurple, .white, .black]

    /// Ручки изменения размера выделения.
    private enum Handle: CaseIterable {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
    }

    /// Что делает текущее перетаскивание мышью.
    private enum Drag {
        case none
        case selecting(start: NSPoint)
        case drawing
        case movingAnnotation(index: Int, last: NSPoint)
        case movingSelection(last: NSPoint)
        case resizing(handle: Handle, original: NSRect, start: NSPoint)
        case resizingAnnotation(index: Int, handle: ItemHandle, original: Annotation, start: NSPoint)
    }

    /// Ручки выбранного нарисованного элемента: концы стрелки или рамка.
    private enum ItemHandle {
        case box(Handle)
        case start
        case end
    }

    /// Отступ рамки выбранного элемента от его содержимого.
    private static let itemInset: CGFloat = 6

    private let image: CGImage
    private let baseImage: NSImage
    private lazy var pixelatedImage: NSImage? = makePixelated()
    private let snapRects: [CGRect]
    private let mode: ScreenshotService.Mode

    private var selection: NSRect?
    private var hoverRect: NSRect?
    private var drag: Drag = .none
    private var annotations: [Annotation] = []
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []
    /// Состояние до перетаскивания: в историю попадает, только если что-то изменилось.
    private var dragSnapshot: [Annotation]?
    private var selectedIndex: Int?
    private var current: Annotation?
    package private(set) var tool: Tool = .arrow
    package private(set) var color: NSColor = .systemRed
    private let lineWidth: CGFloat = 4
    private var toolbar: CaptureToolbar?
    /// Оформить снимок рамкой окна macOS при выдаче (кнопка «Рамка», клавиша F).
    package private(set) var framed = UserDefaults.standard.bool(forKey: Pref.screenshotFrameDefault)
    private var textField: NSTextField?

    private var pixelScale: CGFloat { CGFloat(image.width) / max(bounds.width, 1) }

    private var isSelecting: Bool {
        if case .selecting = drag { return true }
        return false
    }

    package init(frame: NSRect, image: CGImage, snapRects: [CGRect], mode: ScreenshotService.Mode) {
        self.image = image
        self.baseImage = NSImage(cgImage: image, size: frame.size)
        self.snapRects = snapRects
        self.mode = mode
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    package required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    package override var acceptsFirstResponder: Bool { true }
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    package override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    package var hasSelection: Bool { selection != nil }

    /// Следующий шаг коллажа: область уже выделена (как у прошлого шага), панель инструментов на месте.
    package func preselect(_ rect: NSRect) {
        selection = rect.integral.intersection(bounds)
        hoverRect = nil
        showToolbar()
    }

    /// Идёт коллаж шагов: Enter и двойной щелчок добавляют шаг, а не выдают снимок.
    private var stepsActive: Bool { mode == .edit && StepsSession.current != nil }

    package func resetSelection() {
        commitTextField()
        selection = nil
        hoverRect = nil
        drag = .none
        annotations.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        selectedIndex = nil
        current = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
        needsDisplay = true
    }

    // MARK: - Мышь

    private func point(_ event: NSEvent) -> NSPoint {
        let p = convert(event.locationInWindow, from: nil)
        return NSPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private var isEditing: Bool { mode == .edit && selection != nil && toolbar?.isHidden == false }

    /// Окна под курсором выделяются сами (иначе — только своя область).
    private var autoWindow: Bool { UserDefaults.standard.bool(forKey: Pref.screenshotWindowSnap) }

    /// Переключатель «Окно / Область» вверху экрана, пока ничего не выделено.
    private var modeSwitchRect: NSRect {
        let size = NSSize(width: 300, height: 30)
        return NSRect(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 48, width: size.width, height: size.height)
    }

    private var hoveringModeSwitch = false

    package func toggleWindowMode() {
        UserDefaults.standard.set(!autoWindow, forKey: Pref.screenshotWindowSnap)
        hoverRect = nil
        ScreenshotService.shared.redrawAll()
    }

    package override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        updateCursor(at: p)
        guard selection == nil, !isSelecting else { return }
        let overSwitch = modeSwitchRect.contains(p)
        if overSwitch != hoveringModeSwitch {
            hoveringModeSwitch = overSwitch
            needsDisplay = true
        }
        let hover = autoWindow && !modeSwitchRect.contains(p) ? snapRects.first { $0.contains(p) } : nil
        if hover != hoverRect {
            hoverRect = hover
            needsDisplay = true
        }
    }

    private func updateCursor(at p: NSPoint) {
        // Над панелью инструментов и полем надписи — обычные курсоры, не прицел.
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(p) {
            NSCursor.arrow.set()
            return
        }
        if let textField, textField.frame.contains(p) {
            NSCursor.iBeam.set()
            return
        }
        if isEditing, let index = selectedIndex, annotations.indices.contains(index),
           let handle = itemHandle(at: p, of: annotations[index]) {
            itemCursor(handle, of: annotations[index]).set()
            return
        }
        guard isEditing, let selection else {
            NSCursor.crosshair.set()
            return
        }
        if let handle = handle(at: p) {
            Self.cursor(for: handle).set()
        } else if annotationIndex(at: p) != nil {
            NSCursor.openHand.set()
        } else if selection.contains(p) && tool == .select {
            NSCursor.openHand.set()
        } else if selection.contains(p) && tool == .text {
            NSCursor.iBeam.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    package override func mouseDown(with event: NSEvent) {
        let p = point(event)
        if selection == nil, !isSelecting, modeSwitchRect.contains(p) {
            toggleWindowMode()
            return
        }
        if textField != nil {
            commitTextField()
            return
        }

        if isEditing, let selection {
            if let index = selectedIndex, annotations.indices.contains(index),
               let handle = itemHandle(at: p, of: annotations[index]) {
                dragSnapshot = annotations
                drag = .resizingAnnotation(index: index, handle: handle, original: annotations[index], start: p)
                return
            }
            if let handle = handle(at: p) {
                drag = .resizing(handle: handle, original: selection, start: p)
                return
            }
            if selection.contains(p) {
                if event.clickCount == 2 && annotationIndex(at: p) == nil {
                    if stepsActive { addStep() } else { confirmResult() }
                    return
                }
                // Клик по нарисованному — выбрать и перетаскивать.
                if let index = annotationIndex(at: p) {
                    dragSnapshot = annotations
                    selectedIndex = index
                    drag = .movingAnnotation(index: index, last: p)
                    NSCursor.closedHand.set()
                    needsDisplay = true
                    return
                }
                selectedIndex = nil
                switch tool {
                case .select:
                    drag = .movingSelection(last: p)
                    NSCursor.closedHand.set()
                case .text:
                    beginText(at: p)
                case .counter:
                    pushUndo()
                    var marker = Annotation(tool: .counter, color: color, width: lineWidth, points: [p])
                    marker.number = nextCounterNumber()
                    annotations.append(marker)
                    selectedIndex = annotations.count - 1
                    drag = .movingAnnotation(index: annotations.count - 1, last: p)
                case .pen, .marker:
                    current = Annotation(tool: tool, color: color, width: lineWidth, points: [p])
                    drag = .drawing
                default:
                    current = Annotation(tool: tool, color: color, width: lineWidth, points: [p, p])
                    drag = .drawing
                }
                needsDisplay = true
                return
            }
        }

        // Новое выделение.
        ScreenshotService.shared.selectionBegan(in: self)
        toolbar?.isHidden = true
        selectedIndex = nil
        drag = .selecting(start: p)
        selection = nil
        needsDisplay = true
    }

    package override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        switch drag {
        case .none:
            return

        case .selecting(let start):
            selection = Annotation.rect(start, p)

        case .drawing:
            guard var annotation = current else { return }
            switch annotation.tool {
            case .pen, .marker:
                annotation.points.append(p)
            default:
                annotation.points = [annotation.points[0], constrained(p, from: annotation.points[0],
                                                                       tool: annotation.tool, event: event)]
            }
            current = annotation

        case .movingAnnotation(let index, let last):
            guard annotations.indices.contains(index) else { return }
            annotations[index].offset(dx: p.x - last.x, dy: p.y - last.y)
            drag = .movingAnnotation(index: index, last: p)

        case .movingSelection(let last):
            guard var rect = selection else { return }
            rect.origin.x = min(max(0, rect.minX + p.x - last.x), bounds.width - rect.width)
            rect.origin.y = min(max(0, rect.minY + p.y - last.y), bounds.height - rect.height)
            selection = rect
            toolbar?.isHidden = true
            drag = .movingSelection(last: p)

        case .resizing(let handle, let original, let start):
            selection = resized(original, handle: handle, dx: p.x - start.x, dy: p.y - start.y)
            toolbar?.isHidden = true

        case .resizingAnnotation(let index, let handle, let original, let start):
            guard annotations.indices.contains(index) else { return }
            annotations[index] = resizedAnnotation(original, handle: handle, from: start, to: p, event: event)
        }
        needsDisplay = true
    }

    package override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = .none
        switch finished {
        case .selecting:
            if let rect = selection, rect.width >= 4, rect.height >= 4 {
                selection = rect.integral.intersection(bounds)
            } else {
                // Простой клик: снимок окна под курсором или всего экрана;
                // в режиме «Область» клик ничего не снимает — нужно выделить.
                guard autoWindow else {
                    selection = nil
                    needsDisplay = true
                    return
                }
                selection = hoverRect ?? bounds
            }
            hoverRect = nil
            finishSelection()

        case .drawing:
            if let annotation = current, annotation.isMeaningful {
                pushUndo()
                annotations.append(annotation)
                // Только что нарисованное сразу выбрано: можно тянуть за ручки.
                selectedIndex = annotations.count - 1
            }
            current = nil

        case .movingAnnotation:
            NSCursor.openHand.set()
            commitDragSnapshot()

        case .resizingAnnotation:
            commitDragSnapshot()

        case .movingSelection, .resizing:
            if let rect = selection {
                selection = rect.integral.intersection(bounds)
            }
            showToolbar()

        case .none:
            break
        }
        needsDisplay = true
    }

    /// Shift — ровная горизонталь/вертикаль для стрелки и квадрат для фигур.
    private func constrained(_ p: NSPoint, from start: NSPoint, tool: Tool, event: NSEvent) -> NSPoint {
        guard event.modifierFlags.contains(.shift) else { return p }
        let dx = p.x - start.x, dy = p.y - start.y
        if tool == .arrow {
            return abs(dx) > abs(dy) ? NSPoint(x: p.x, y: start.y) : NSPoint(x: start.x, y: p.y)
        }
        let side = max(abs(dx), abs(dy))
        return NSPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    private func finishSelection() {
        if mode == .ocr {
            if let cropped = renderSelection(includeAnnotations: false) {
                ScreenshotService.shared.recognizeText(cropped)
            }
            return
        }
        showToolbar()
    }

    // MARK: - Ручки выделения

    private static func cursor(for handle: Handle) -> NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch handle {
            case .bottomLeft: position = .bottomLeft
            case .bottom: position = .bottom
            case .bottomRight: position = .bottomRight
            case .right: position = .right
            case .topRight: position = .topRight
            case .top: position = .top
            case .topLeft: position = .topLeft
            case .left: position = .left
            }
            return .frameResize(position: position, directions: .all)
        }
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }

    private func handlePoint(_ handle: Handle, in rect: NSRect) -> NSPoint {
        switch handle {
        case .bottomLeft: return NSPoint(x: rect.minX, y: rect.minY)
        case .bottom: return NSPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: return NSPoint(x: rect.maxX, y: rect.minY)
        case .right: return NSPoint(x: rect.maxX, y: rect.midY)
        case .topRight: return NSPoint(x: rect.maxX, y: rect.maxY)
        case .top: return NSPoint(x: rect.midX, y: rect.maxY)
        case .topLeft: return NSPoint(x: rect.minX, y: rect.maxY)
        case .left: return NSPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func handle(at p: NSPoint) -> Handle? {
        guard let selection else { return nil }
        return Handle.allCases.first { handle in
            let c = handlePoint(handle, in: selection)
            return abs(c.x - p.x) <= 7 && abs(c.y - p.y) <= 7
        }
    }

    private func resized(_ rect: NSRect, handle: Handle, dx: CGFloat, dy: CGFloat) -> NSRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        switch handle {
        case .left, .topLeft, .bottomLeft: minX += dx
        case .right, .topRight, .bottomRight: maxX += dx
        default: break
        }
        switch handle {
        case .bottom, .bottomLeft, .bottomRight: minY += dy
        case .top, .topLeft, .topRight: maxY += dy
        default: break
        }
        let a = NSPoint(x: min(max(minX, 0), bounds.width), y: min(max(minY, 0), bounds.height))
        let b = NSPoint(x: min(max(maxX, 0), bounds.width), y: min(max(maxY, 0), bounds.height))
        var result = Annotation.rect(a, b)
        result.size.width = max(result.width, 8)
        result.size.height = max(result.height, 8)
        return result
    }

    // MARK: - Нарисованные элементы

    private func itemHandles(_ annotation: Annotation) -> [(ItemHandle, NSPoint)] {
        if annotation.tool == .arrow {
            guard let a = annotation.points.first, let b = annotation.points.last else { return [] }
            return [(.start, a), (.end, b)]
        }
        let box = annotation.bounds.insetBy(dx: -Self.itemInset, dy: -Self.itemInset)
        let handles: [Handle] = annotation.scalesUniformly
            ? [.bottomLeft, .bottomRight, .topRight, .topLeft]
            : Handle.allCases
        return handles.map { (.box($0), handlePoint($0, in: box)) }
    }

    private func itemHandle(at p: NSPoint, of annotation: Annotation) -> ItemHandle? {
        itemHandles(annotation).first { abs($0.1.x - p.x) <= 7 && abs($0.1.y - p.y) <= 7 }?.0
    }

    private func itemCursor(_ handle: ItemHandle, of annotation: Annotation) -> NSCursor {
        switch handle {
        case .box(let h):
            return Self.cursor(for: h)
        case .start, .end:
            // Курсор по направлению от противоположного конца стрелки.
            guard let a = annotation.points.first, let b = annotation.points.last else { return .crosshair }
            let from = { if case .start = handle { return b } else { return a } }()
            let to = { if case .start = handle { return a } else { return b } }()
            let angle = atan2(to.y - from.y, to.x - from.x)
            let octant = Int(((angle + .pi) / (.pi / 4)).rounded()) % 8
            let order: [Handle] = [.left, .bottomLeft, .bottom, .bottomRight, .right, .topRight, .top, .topLeft]
            return Self.cursor(for: order[octant])
        }
    }

    private static func opposite(_ handle: Handle) -> Handle {
        switch handle {
        case .bottomLeft: return .topRight
        case .bottom: return .top
        case .bottomRight: return .topLeft
        case .right: return .left
        case .topRight: return .bottomLeft
        case .top: return .bottom
        case .topLeft: return .bottomRight
        case .left: return .right
        }
    }

    private func resizedAnnotation(_ original: Annotation, handle: ItemHandle, from start: NSPoint,
                                   to p: NSPoint, event: NSEvent) -> Annotation {
        var result = original
        switch handle {
        case .start:
            guard let end = original.points.last else { return original }
            result.points[0] = constrained(p, from: end, tool: .arrow, event: event)
        case .end:
            guard let first = original.points.first else { return original }
            result.points[result.points.count - 1] = constrained(p, from: first, tool: .arrow, event: event)
        case .box(let h):
            let inset = Self.itemInset
            let content = original.bounds
            let outline = resized(content.insetBy(dx: -inset, dy: -inset), handle: h,
                                  dx: p.x - start.x, dy: p.y - start.y)
            let target = NSRect(x: outline.minX + inset, y: outline.minY + inset,
                                width: max(outline.width - inset * 2, 2), height: max(outline.height - inset * 2, 2))
            result.fit(from: content, to: target, anchor: handlePoint(Self.opposite(h), in: content))
        }
        return result
    }

    private func annotationIndex(at p: NSPoint) -> Int? {
        annotations.indices.reversed().first { annotations[$0].hitTest(p) }
    }

    private func nextCounterNumber() -> Int {
        (annotations.filter { $0.tool == .counter }.map(\.number).max() ?? 0) + 1
    }

    private func pushUndo() {
        pushUndo(annotations)
    }

    private func pushUndo(_ state: [Annotation]) {
        undoStack.append(state)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func commitDragSnapshot() {
        if let snapshot = dragSnapshot, snapshot != annotations { pushUndo(snapshot) }
        dragSnapshot = nil
    }

    private func deleteSelected() {
        guard let index = selectedIndex, annotations.indices.contains(index) else { return }
        pushUndo()
        annotations.remove(at: index)
        selectedIndex = nil
        needsDisplay = true
    }

    // MARK: - Клавиатура

    package override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true,
              event.modifierFlags.contains(.command),
              !(window?.firstResponder is NSText) else {
            return super.performKeyEquivalent(with: event)
        }
        return handleKey(event) || super.performKeyEquivalent(with: event)
    }

    /// Идёт ввод текста в поле надписи: клавиши должны попадать в него.
    package var isEditingText: Bool { textField != nil }

    /// Обрабатывает клавишу оверлея; `false` — клавиша не наша.
    /// Вызывается и из keyDown, и из перехватчика клавиш ScreenshotService,
    /// который работает, даже если окно оверлея не стало ключевым.
    package func handleKey(_ event: NSEvent) -> Bool {
        // Только коды клавиш: в русской раскладке ⌘C приходит как «⌘с».
        let code = Int(event.keyCode)
        let flags = event.modifierFlags
        // ⌘Z / ⌃Z — отменить, ⇧⌘Z / ⇧⌃Z — повторить.
        if !flags.intersection([.command, .control]).isEmpty, code == kVK_ANSI_Z {
            if flags.contains(.shift) { redo() } else { undo() }
            return true
        }
        if flags.contains(.control) { return false }
        if flags.contains(.command) {
            switch code {
            case kVK_ANSI_C:
                if selection != nil { copyResult() }
            case kVK_ANSI_S:
                if selection != nil { saveResult() }
            case kVK_ANSI_W:
                ScreenshotService.shared.close()
            default:
                return false
            }
            return true
        }
        switch code {
        case kVK_Tab where selection == nil:
            toggleWindowMode()
        case kVK_Escape:
            if selectedIndex != nil {
                selectedIndex = nil
                needsDisplay = true
            } else {
                ScreenshotService.shared.close()
            }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if selection != nil {
                if stepsActive { addStep() } else { confirmResult() }
            }
        case kVK_Delete, kVK_ForwardDelete:
            deleteSelected()
        default:
            guard selection != nil, mode == .edit else { return false }
            if code == kVK_ANSI_V {
                select(tool: .select)
            } else if code == kVK_ANSI_A {
                addStep()
            } else if code == kVK_ANSI_F {
                toggleFrame()
            } else if code == kVK_ANSI_R {
                startRecording()
            } else if let n = Self.digitKeys.firstIndex(of: code) ?? Self.keypadDigitKeys.firstIndex(of: code),
                      n < Tool.numbered.count {
                select(tool: Tool.numbered[n])
            } else {
                return false
            }
        }
        return true
    }

    /// Клавиши 1…7 в верхнем ряду и на цифровом блоке.
    private static let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7]
    private static let keypadDigitKeys = [kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                                          kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7]

    // MARK: - Действия панели

    package func select(tool: Tool) {
        commitTextField()
        self.tool = tool
        toolbar?.update(tool: tool, color: color)
    }

    package func cycleColor() {
        let index = Self.palette.firstIndex(of: color) ?? 0
        color = Self.palette[(index + 1) % Self.palette.count]
        textField?.textColor = color
        if let selectedIndex, annotations.indices.contains(selectedIndex) {
            pushUndo()
            annotations[selectedIndex].color = color
        }
        toolbar?.update(tool: tool, color: color)
        needsDisplay = true
    }

    package func undo() {
        if textField != nil {
            textField?.removeFromSuperview()
            textField = nil
            window?.makeFirstResponder(self)
        } else if let previous = undoStack.popLast() {
            redoStack.append(annotations)
            annotations = previous
            selectedIndex = nil
        }
        needsDisplay = true
    }

    package func redo() {
        guard textField == nil, let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        selectedIndex = nil
        needsDisplay = true
    }

    /// Итоговая картинка для буфера / файла: с рамкой, если она включена.
    private func exportImage() -> CGImage? {
        guard let result = renderSelection() else { return nil }
        guard framed else { return result }
        return ShotComposer.framedSingle(result, unit: pixelScale) ?? result
    }

    package func toggleFrame() {
        framed.toggle()
        toolbar?.update(framed: framed)
    }

    package func copyResult() {
        guard let result = exportImage() else { return }
        ScreenshotService.shared.copy(result)
    }

    /// Enter / двойной клик: в буфер, в папку или туда и туда — по настройке.
    package func confirmResult() {
        guard let result = exportImage() else { return }
        ScreenshotService.shared.deliver(result)
    }

    /// «Шаг +»: снимок уходит в коллаж шагов, оверлей закрывается. Область запоминается (в глобальных точках),
    /// чтобы «Ещё шаг» предложил её снова.
    package func addStep() {
        guard let result = renderSelection() else { return }
        let global = selection.flatMap { rect in window.map { rect.offsetBy(dx: $0.frame.minX, dy: $0.frame.minY) } }
        StepsSession.add(result, unit: pixelScale, rect: global)
        ScreenshotService.shared.close()
    }

    package func saveResult() {
        guard let result = exportImage() else { return }
        ScreenshotService.shared.save(result)
    }

    package func recognizeText() {
        guard let result = renderSelection(includeAnnotations: false) else { return }
        ScreenshotService.shared.recognizeText(result)
    }

    package func startScrollCapture() {
        guard let selection, let window else { return }
        let global = selection.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        ScreenshotService.shared.startScrollCapture(rect: global)
    }

    package func startRecording() {
        guard let selection, let window else { return }
        let global = selection.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        ScreenshotService.shared.startRecording(rect: global)
    }

    package func closeCapture() {
        ScreenshotService.shared.close()
    }

    private func showToolbar() {
        guard let selection else { return }
        let bar = toolbar ?? CaptureToolbar(owner: self)
        if toolbar == nil {
            addSubview(bar)
            toolbar = bar
        }
        bar.isHidden = false
        bar.update(tool: tool, color: color)
        bar.update(framed: framed)
        let size = bar.frame.size
        let x = min(max(8, selection.midX - size.width / 2), bounds.width - size.width - 8)
        var y = selection.minY - size.height - 12
        if y < 8 { y = selection.maxY + 12 }
        if y + size.height > bounds.height - 8 { y = selection.minY + 12 }
        bar.setFrameOrigin(NSPoint(x: x, y: y))
        needsDisplay = true
    }

    // MARK: - Текст

    private func beginText(at p: NSPoint) {
        let field = NSTextField(string: "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 22, weight: .bold)
        field.textColor = color
        field.placeholderString = L("Текст")
        field.delegate = self
        field.frame = NSRect(x: p.x, y: p.y - 15, width: max(120, min(500, bounds.width - p.x - 8)), height: 30)
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
    }

    package func controlTextDidEndEditing(_ obj: Notification) {
        commitTextField()
    }

    private func commitTextField() {
        guard let field = textField else { return }
        textField = nil
        var annotation = Annotation(tool: .text, color: field.textColor ?? color, width: lineWidth,
                                    points: [NSPoint(x: field.frame.minX + 2, y: field.frame.minY + 3)])
        annotation.text = field.stringValue
        field.removeFromSuperview()
        if annotation.isMeaningful {
            pushUndo()
            annotations.append(annotation)
            selectedIndex = annotations.count - 1
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: - Отрисовка

    /// «Окно (авто) | Область» — клик или Tab переключает.
    private func drawModeSwitch() {
        let rect = modeSwitchRect
        let pill = NSBezierPath(roundedRect: rect, xRadius: 15, yRadius: 15)
        DS.Palette.panel.setFill()
        pill.fill()
        DS.Palette.line.setStroke()
        pill.lineWidth = 1
        pill.stroke()
        let half = rect.width / 2
        let active = NSRect(x: autoWindow ? rect.minX + 3 : rect.minX + half, y: rect.minY + 3,
                            width: half - 3, height: rect.height - 6)
        DS.Palette.acc.setFill()
        NSBezierPath(roundedRect: active, xRadius: 12, yRadius: 12).fill()
        for (index, title) in [L("Окно под курсором"), L("Своя область")].enumerated() {
            let isActive = (index == 0) == autoWindow
            let text = NSAttributedString(string: title, attributes: [
                .font: CaptureFont.manrope(12, isActive ? .heavy : .semibold),
                .foregroundColor: isActive ? DS.Palette.accInk : DS.Palette.mute,
            ])
            let size = text.size()
            let x = rect.minX + half * CGFloat(index) + (half - size.width) / 2
            text.draw(at: NSPoint(x: x, y: rect.midY - size.height / 2))
        }
        // Подсказка — только при наведении на переключатель.
        guard hoveringModeSwitch else { return }
        let hint = NSAttributedString(string: L("Клик или Tab — переключить режим"), attributes: [
            .font: CaptureFont.manrope(11, .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.9),
        ])
        hint.draw(at: NSPoint(x: rect.midX - hint.size().width / 2, y: rect.minY - 16))
    }

    package override func draw(_ dirtyRect: NSRect) {
        baseImage.draw(in: bounds)

        guard let selection else {
            if let hoverRect {
                dim(outside: hoverRect, alpha: 0.3)
                let border = NSBezierPath(rect: hoverRect.insetBy(dx: 1, dy: 1))
                border.lineWidth = 2
                DS.Palette.acc.setStroke()
                border.stroke()
            } else {
                NSColor.black.withAlphaComponent(0.3).setFill()
                bounds.fill()
            }
            drawModeSwitch()
            return
        }

        let needsPixelated = annotations.contains { $0.tool == .pixelate } || current?.tool == .pixelate
        let pixelated = needsPixelated ? pixelatedImage : nil
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        for annotation in annotations { annotation.draw(pixelated: pixelated, canvas: bounds) }
        current?.draw(pixelated: pixelated, canvas: bounds)
        NSGraphicsContext.restoreGraphicsState()

        dim(outside: selection, alpha: 0.45)
        let border = NSBezierPath(roundedRect: selection.insetBy(dx: -1, dy: -1), xRadius: 2, yRadius: 2)
        border.lineWidth = 2
        DS.Palette.acc.setStroke()
        border.stroke()

        if let selectedIndex, annotations.indices.contains(selectedIndex) {
            let outline = NSBezierPath(rect: annotations[selectedIndex].bounds.insetBy(dx: -6, dy: -6))
            outline.lineWidth = 1
            outline.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.white.setStroke()
            outline.stroke()
            if isEditing {
                for (_, c) in itemHandles(annotations[selectedIndex]) {
                    let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
                    DS.Palette.panel.setFill()
                    dot.fill()
                    dot.lineWidth = 2
                    DS.Palette.acc.setStroke()
                    dot.stroke()
                }
            }
        }

        if isEditing {
            for handle in Handle.allCases {
                let c = handlePoint(handle, in: selection)
                let square = NSBezierPath(roundedRect: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9),
                                          xRadius: 3, yRadius: 3)
                DS.Palette.acc.setFill()
                square.fill()
                DS.Palette.accInk.withAlphaComponent(0.5).setStroke()
                square.lineWidth = 1
                square.stroke()
            }
        }

        switch drag {
        case .selecting, .resizing, .movingSelection: drawSizeLabel(for: selection)
        default:
            if mode == .edit, let hint = StepsSession.captureHint { drawStepsHint(hint) }
        }
    }

    /// Подсказка коллажа вверху экрана: какой это шаг и что сделает Enter.
    private func drawStepsHint(_ hint: String) {
        let text = NSAttributedString(string: L("%@ · потяните, чтобы выбрать другую область", "\(hint)"), attributes: [
            .font: CaptureFont.manrope(12, .semibold), .foregroundColor: DS.Palette.text,
        ])
        let size = text.size()
        let pill = NSRect(x: bounds.midX - size.width / 2 - 14, y: bounds.maxY - size.height - 60,
                          width: size.width + 28, height: size.height + 12)
        // Не поверх выделения: если оно наверху, подсказка — внизу.
        let rect = selection.map { $0.intersects(pill.insetBy(dx: 0, dy: -8)) } == true
            ? pill.offsetBy(dx: 0, dy: -(pill.minY - 48)) : pill
        let shape = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        DS.Palette.panel.setFill()
        shape.fill()
        DS.Palette.line.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        text.draw(at: NSPoint(x: rect.minX + 14, y: rect.minY + 6))
    }

    private func dim(outside rect: NSRect, alpha: CGFloat) {
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: rect))
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(alpha).setFill()
        path.fill()
    }

    /// Плашка размера: JetBrains Mono 12, лайм с `accInk`, радиус 7, над левым верхним углом рамки.
    private func drawSizeLabel(for rect: NSRect) {
        Self.drawSizeBadge(width: Int(rect.width * pixelScale), height: Int(rect.height * pixelScale),
                           selection: rect, canvas: bounds)
    }

    package static func drawSizeBadge(width: Int, height: Int, selection rect: NSRect, canvas: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CaptureFont.mono(12),
            .foregroundColor: DS.Palette.accInk,
        ]
        let string = NSAttributedString(string: "\(width) × \(height)", attributes: attributes)
        let size = string.size()
        var origin = NSPoint(x: rect.minX - 1, y: rect.maxY + 8)
        if origin.y + size.height + 6 > canvas.height { origin.y = rect.maxY - size.height - 12 }
        let background = NSRect(x: origin.x, y: origin.y, width: size.width + 16, height: size.height + 6)
        DS.Palette.acc.setFill()
        NSBezierPath(roundedRect: background, xRadius: 7, yRadius: 7).fill()
        string.draw(at: NSPoint(x: origin.x + 8, y: origin.y + 3))
    }

    // MARK: - Итоговое изображение

    package func renderSelection(includeAnnotations: Bool = true) -> CGImage? {
        commitTextField()
        guard let rect = selection?.intersection(bounds), rect.width >= 1, rect.height >= 1 else { return nil }
        let scale = pixelScale
        let width = Int((rect.width * scale).rounded())
        let height = Int((rect.height * scale).rounded())
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let preferred = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? sRGB
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: preferred, bitmapInfo: bitmapInfo)
                ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                             bytesPerRow: 0, space: sRGB, bitmapInfo: bitmapInfo) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        baseImage.draw(in: bounds)
        if includeAnnotations {
            let pixelated = annotations.contains { $0.tool == .pixelate } ? pixelatedImage : nil
            for annotation in annotations { annotation.draw(pixelated: pixelated, canvas: bounds) }
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private func makePixelated() -> NSImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(12 * pixelScale, forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: input.extent),
              let cgImage = CIContext().createCGImage(output, from: input.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: bounds.size)
    }
}
