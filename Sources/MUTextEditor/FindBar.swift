import AppKit
import SwiftUI
import MUCore
import MUDesign

/// Поиск и замена в текущей вкладке: запрос, опции, совпадения и переходы по ним.
@MainActor
package final class EditorSearch: ObservableObject {
    package weak var workspace: EditorWorkspace?
    @Published package var query = "" { didSet { if query != oldValue { schedule() } } }
    @Published package var replacement = ""
    @Published package var options = SearchOptions() {
        didSet {
            guard options != oldValue else { return }
            if options.inSelection != oldValue.inSelection { captureScope() }
            schedule()
        }
    }
    @Published package private(set) var error: String?
    @Published package private(set) var count = 0
    @Published package private(set) var truncated = false
    @Published package private(set) var current: Int?
    /// Переход «через край» — показать «с начала» / «с конца».
    @Published package private(set) var wrapped = false
    /// Итог «Заменить все».
    @Published package private(set) var note: String?

    /// Регулярное выражение ищется в фоне: долгий перебор не держит главный поток (а с ним и перехваты клавиш
    /// всего приложения). Пока ищет — «Ищу…», новый запрос или правка прерывают прежний поиск.
    @Published package private(set) var searching = false

    /// «В выделении»: где искать (выделение на момент включения опции).
    private var scope: NSRange?
    private var pending: DispatchWorkItem?
    private var generation = 0
    private var running: TextSearch.Cancellation?
    /// ⌘G нажали, пока поиск ещё идёт, — перейти, когда найдётся.
    private var nextAfterSearch: Bool?
    private let queue = DispatchQueue(label: "macutils.editor.search", qos: .userInitiated)

    private var tab: EditorTab? { workspace?.current }

    /// «Документ»: совпадения в колонтитулах и общий список (тело + колонтитулы) в порядке страниц.
    private var headerMatches: [HeaderFindMatch] = []
    private var items: [(item: DocFindItem, key: DocFindKey)] = []

    // В «Документе» ищем по видимому тексту страниц (не по кодам RTF): совпадения — показанные единицы, подсветка — на страницах,
    // замена — точечные правки исходника через `DocumentController`.
    private var doc: DocumentController? { tab?.mode == .document ? tab?.documentController : nil }
    private var haystack: NSString { doc.map { $0.storage.string as NSString } ?? tab?.text ?? "" }
    private var haystackLength: Int { doc?.storage.length ?? tab?.storage.length ?? 0 }
    private var currentSelection: NSRange { doc?.selectedUnits ?? tab?.textView.selectedRange() ?? NSRange(location: 0, length: 0) }
    private var matchList: [NSRange] { doc?.findMatches ?? tab?.matches ?? [] }
    private var revision: Int { doc != nil ? (tab?.sourceRevision ?? 0) : (tab?.textVersion ?? 0) }

    private func setMatches(_ ranges: [NSRange], current: Int?, in tab: EditorTab) {
        if let doc { doc.setFindMatches(ranges, current: current) } else { tab.setMatches(ranges, current: current) }
    }
    package var isActive: Bool { workspace?.findMode != nil }

    /// Открыть панель: выделенный текст в одной строке становится запросом, выделение в несколько строк — областью «В выделении».
    package func prepare(from tab: EditorTab) {
        let selection = doc?.selectedUnits ?? tab.textView.selectedRange()
        guard selection.length > 0 else { return }
        let selected = haystack.substring(with: selection)
        if selected.contains(where: \.isNewline) {
            options.inSelection = true
            scope = selection
        } else if selection.length <= 500 {
            query = options.regex ? NSRegularExpression.escapedPattern(for: selected) : selected
        }
    }

    private func captureScope() {
        guard options.inSelection, tab != nil else { scope = nil; return }
        let selection = currentSelection
        scope = selection.length > 0 ? selection : nil
    }

    package func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    package func tabChanged() {
        scope = nil
        if isActive { refresh() }
    }

    package func clear() {
        stopRunning()
        for tab in workspace?.tabs ?? [] where !tab.matches.isEmpty { tab.setMatches([], current: nil) }
        for tab in workspace?.tabs ?? [] { tab.documentController?.setFindMatches([], current: nil) }
        count = 0
        current = nil
        error = nil
        note = nil
        headerMatches = []
        items = []
    }

    private var searchScope: NSRange? {
        guard options.inSelection, let scope, tab != nil else { return nil }
        let full = NSRange(location: 0, length: haystackLength)
        let clipped = NSIntersectionRange(scope, full)
        return clipped.length > 0 ? clipped : nil
    }

    /// Пересчитать совпадения в текущей вкладке; текущее — первое не раньше курсора. Обычный текст — сразу
    /// (10 МБ — десятки миллисекунд), регулярное выражение — в фоне с отменой.
    package func refresh() {
        pending?.cancel()
        pending = nil
        stopRunning()
        guard let tab, isActive else { return }
        note = nil
        wrapped = false
        guard !query.isEmpty else {
            error = nil
            count = 0
            truncated = false
            current = nil
            headerMatches = []
            items = []
            setMatches([], current: nil, in: tab)
            return
        }
        let query = self.query, options = self.options, scope = searchScope
        guard options.regex else {
            finish(Result { try TextSearch.find(query, in: haystack, options: options, scope: scope) }, timedOut: false, tab: tab)
            return
        }
        let generation = self.generation
        let snapshot = UncheckedSendable(haystack.copy() as! NSString)
        let cancel = TextSearch.Cancellation()
        running = cancel
        searching = true
        queue.async { [weak self] in
            let outcome = Result { try TextSearch.find(query, in: snapshot.value, options: options, scope: scope, isCancelled: { cancel.isCancelled }) }
            let timedOut = cancel.timedOut
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation, let tab = self.tab else { return }
                    self.searching = false
                    self.running = nil
                    self.finish(outcome, timedOut: timedOut, tab: tab)
                    if let backwards = self.nextAfterSearch {
                        self.nextAfterSearch = nil
                        self.next(backwards: backwards)
                    }
                }
            }
        }
    }

    private func finish(_ outcome: Result<TextSearch.Result, Error>, timedOut: Bool, tab: EditorTab) {
        switch outcome {
        case .success(let result):
            error = nil
            truncated = result.truncated
            if let doc {
                // Тело и колонтитулы — одним списком в порядке страниц; «в выделении» колонтитулов не касается.
                headerMatches = searchScope == nil ? ((try? doc.headerFindMatches(query: query, options: options)) ?? []) : []
                items = doc.orderedFindItems(body: result.ranges, headers: headerMatches)
                count = items.count
                let anchor = selectionKey(doc)
                let index = items.firstIndex { $0.key >= anchor } ?? (items.isEmpty ? nil : 0)
                current = index
                if let index, case .body(let bodyIndex) = items[index].item {
                    setMatches(result.ranges, current: bodyIndex, in: tab)
                } else {
                    setMatches(result.ranges, current: nil, in: tab)
                }
                return
            }
            headerMatches = []
            items = []
            count = result.ranges.count
            let selection = currentSelection
            current = result.ranges.firstIndex { $0 == selection } ?? result.ranges.firstIndex { $0.location >= selection.location }
                ?? (result.ranges.isEmpty ? nil : 0)
            setMatches(result.ranges, current: current, in: tab)
        case .failure(let failure):
            error = timedOut ? L("Выражение ищет слишком долго") : failure.localizedDescription
            count = 0
            current = nil
            headerMatches = []
            items = []
            setMatches([], current: nil, in: tab)
        }
    }

    /// Где сейчас курсор в порядке страниц: в открытой правке колонтитула — там, иначе в теле.
    private func selectionKey(_ doc: DocumentController) -> DocFindKey {
        if let session = doc.openHeaderSession, let page = session.page, let index = doc.pagesView.pages.firstIndex(where: { $0 === page }) {
            return DocFindKey(page: index, band: session.isHeader ? 0 : 2, offset: session.textView.selectedRange().location)
        }
        let selection = doc.selectedUnits
        return DocFindKey(page: doc.pageIndex(ofUnit: selection.location), band: 1, offset: selection.location)
    }

    /// Совпадение в колонтитуле, которое сейчас выделено в правке колонтитула.
    private func selectedHeaderMatch(_ doc: DocumentController) -> HeaderFindMatch? {
        guard let session = doc.openHeaderSession else { return nil }
        let selection = session.textView.selectedRange()
        return headerMatches.first { $0.section == session.section && $0.kind == session.kind && $0.units == selection }
    }

    /// Прервать фоновый поиск или замену (новый запрос, правка, другая вкладка, закрытие панели).
    private func stopRunning() {
        generation += 1
        running?.cancel()
        running = nil
        searching = false
        nextAfterSearch = nil
    }

    /// ⌘G / ⇧⌘G: следующее или предыдущее совпадение, по кругу.
    package func next(backwards: Bool = false) {
        guard let tab else { return }
        if let doc, !items.isEmpty, pending == nil {
            return nextInDocument(doc, backwards: backwards, tab: tab)
        }
        if pending != nil || (matchList.isEmpty && !searching && items.isEmpty) { refresh() }
        if searching {
            nextAfterSearch = backwards
            return
        }
        if let doc, !items.isEmpty { return nextInDocument(doc, backwards: backwards, tab: tab) }
        guard let found = TextSearch.next(in: matchList, after: currentSelection, backwards: backwards) else {
            Feedback.beep()
            return
        }
        current = found.index
        wrapped = found.wrapped
        let matches = matchList
        setMatches(matches, current: found.index, in: tab)
        if let doc { doc.revealFind(found.index) } else { tab.reveal(matches[found.index]) }
    }

    /// ⌘G в «Документе»: следующее (предыдущее) совпадение тела или колонтитула по порядку страниц, по кругу.
    private func nextInDocument(_ doc: DocumentController, backwards: Bool, tab: EditorTab) {
        let anchor = selectionKey(doc)
        var index: Int
        if backwards {
            if let before = items.lastIndex(where: { $0.key < anchor }) { index = before; wrapped = false } else { index = items.count - 1; wrapped = true }
        } else {
            if let after = items.firstIndex(where: { $0.key > anchor }) { index = after; wrapped = false } else { index = 0; wrapped = true }
        }
        current = index
        switch items[index].item {
        case .body(let bodyIndex):
            doc.closeHeaderEditing()
            setMatches(doc.findMatches, current: bodyIndex, in: tab)
            doc.revealFind(bodyIndex)
        case .header(let headerIndex):
            setMatches(doc.findMatches, current: nil, in: tab)
            doc.revealHeaderMatch(headerMatches[headerIndex])
        }
    }

    /// «Заменить»: текущее совпадение (если выделено оно) — и к следующему.
    package func replaceOne() {
        guard let tab, error == nil, !query.isEmpty else { return }
        if let doc, let match = selectedHeaderMatch(doc), let session = doc.openHeaderSession,
           let string = try? TextSearch.replacement(for: match.units, query, template: replacement, in: session.storage.string as NSString, options: options) {
            session.replace(match.units, with: string)
            refresh()
            next()
            return
        }
        let selection = currentSelection
        if matchList.contains(selection),
           let string = try? TextSearch.replacement(for: selection, query, template: replacement, in: haystack, options: options) {
            if let doc {
                if !doc.perform(replacing: selection, with: string) { note = doc.notice ?? L("Здесь заменить нельзя") }
            } else {
                tab.textView.replace([selection], with: [string], actionName: L("Заменить"))
                tab.textView.setSelectedRange(NSRange(location: selection.location + (string as NSString).length, length: 0))
            }
            refresh()
        }
        next()
    }

    /// «Заменить все» одним шагом отмены. С регулярным выражением замены считаются в фоне и применяются, только если
    /// текст за это время не меняли.
    package func replaceAll() {
        guard let tab, !query.isEmpty else { return }
        let query = self.query, template = replacement, options = self.options, scope = searchScope
        guard options.regex else {
            apply(Result { try TextSearch.replacements(query, template: template, in: haystack, options: options, scope: scope) },
                  timedOut: false, to: tab)
            return
        }
        stopRunning()
        let generation = self.generation, version = revision
        let snapshot = UncheckedSendable(haystack.copy() as! NSString)
        let cancel = TextSearch.Cancellation()
        running = cancel
        searching = true
        queue.async { [weak self] in
            let outcome = Result {
                try TextSearch.replacements(query, template: template, in: snapshot.value, options: options, scope: scope,
                                            isCancelled: { cancel.isCancelled })
            }
            let timedOut = cancel.timedOut
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.searching = false
                    self.running = nil
                    guard self.revision == version else {
                        self.note = L("Текст изменился — замените ещё раз")
                        return
                    }
                    self.apply(outcome, timedOut: timedOut, to: tab)
                }
            }
        }
    }

    private func apply(_ outcome: Result<(ranges: [NSRange], strings: [String]), Error>, timedOut: Bool, to tab: EditorTab) {
        switch outcome {
        case .success(let plan):
            // «Документ»: колонтитулы заменяются вместе с телом (в «в выделении» — нет).
            var headerPairs: [(match: HeaderFindMatch, string: String)] = []
            if let doc, searchScope == nil {
                var headerOptions = options
                headerOptions.inSelection = false
                for target in doc.headerFindTargets() where target.string.length > 0 {
                    guard let found = try? TextSearch.replacements(query, template: replacement, in: target.string, options: headerOptions, scope: nil) else { continue }
                    for (range, string) in zip(found.ranges, found.strings) {
                        headerPairs.append((HeaderFindMatch(section: target.section, kind: target.kind, page: target.page, units: range), string))
                    }
                }
            }
            guard !plan.ranges.isEmpty || !headerPairs.isEmpty else {
                note = L("Совпадений нет")
                return
            }
            if let doc {
                let outcome = doc.replaceAll(plan.ranges, with: plan.strings, headers: headerPairs)
                refresh()
                let total = outcome.done + outcome.headerDone
                var text = L("Заменено: %lld", total)
                if outcome.headerDone > 0 { text += " " + L("(в колонтитулах: %lld)", outcome.headerDone) }
                let skipped = outcome.skipped + outcome.headerSkipped
                if skipped > 0 { text += "; " + L("пропущено: %lld — их нельзя править в «Документе»", skipped) }
                note = text
                return
            }
            tab.textView.replace(plan.ranges, with: plan.strings, actionName: L("Заменить все"))
            refresh()
            note = L("Заменено: %lld", plan.ranges.count)
        case .failure(let failure):
            error = timedOut ? L("Выражение ищет слишком долго") : failure.localizedDescription
        }
    }

    /// «1 из 4», «20 000+», «Нет совпадений».
    package var counter: String {
        if query.isEmpty { return "" }
        if searching { return L("Ищу…") }
        if count == 0 { return L("Нет совпадений") }
        if truncated { return "\(Self.number(TextSearch.limit))+" }
        if let current { return L("%lld из %@", current + 1, Self.number(count)) }
        return Self.number(count)
    }

    package static func number(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = "\u{202F}"
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

// MARK: - Панель

/// Панель над текстом (⌘F — поиск, ⌥⌘F — с заменой), как на макете c.
package struct FindBar: View {
    @ObservedObject package var workspace: EditorWorkspace
    @ObservedObject package var search: EditorSearch
    @FocusState private var focus: Field?

    private enum Field { case query, replacement }

    package var body: some View {
        VStack(spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                field(icon: "magnifyingglass", placeholder: L("Найти"), text: $search.query, focused: .query, trailing: trailing,
                      error: search.error != nil)
                    .onSubmit { search.next() }
                option("Aa", help: L("Учитывать регистр"), isOn: $search.options.caseSensitive)
                option("ab", help: L("Слово целиком"), isOn: $search.options.wholeWord, underline: true)
                option(".*", help: L("Регулярное выражение"), isOn: $search.options.regex)
                option("[ ]", help: L("Только в выделении"), isOn: $search.options.inSelection)
                IconButton(L("Предыдущее (⇧⌘G)"), systemImage: "chevron.up", compact: true) { search.next(backwards: true) }
                    .disabled(search.count == 0)
                IconButton(L("Следующее (⌘G)"), systemImage: "chevron.down", compact: true) { search.next() }
                    .disabled(search.count == 0)
                IconButton(L("Закрыть (Esc)"), systemImage: "xmark", compact: true) { EditorWindowController.shared.hideFind() }
            }
            if workspace.findMode == true {
                HStack(spacing: DS.Space.s) {
                    field(icon: "arrow.2.squarepath", placeholder: L("Заменить на"), text: $search.replacement, focused: .replacement,
                          trailing: search.note, error: false)
                        .onSubmit { search.replaceOne() }
                    Button(L("Заменить")) { search.replaceOne() }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                        .disabled(search.count == 0)
                    Button(L("Заменить все")) { search.replaceAll() }
                        .buttonStyle(.graphite(.primary, size: .compact))
                        .disabled(search.query.isEmpty || search.error != nil)
                    Button(L("В папке…")) { EditorWindowController.shared.showFolderSearch() }
                        .buttonStyle(.graphite(.ghost, size: .compact))
                        .help(L("Найти и заменить во всех файлах папки (⇧⌘F)"))
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 10)
        .background(Color.dsSide)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.dsLine).frame(height: 1) }
        .onAppear { focus = .query }
        .onExitCommand { EditorWindowController.shared.hideFind() }
        .onReceive(NotificationCenter.default.publisher(for: .editorFocusFind)) { _ in focus = .query }
    }

    private var trailing: String? {
        if let error = search.error { return error }
        guard !search.query.isEmpty else { return nil }
        if search.wrapped { return L("%@ · с начала", search.counter) }
        return search.counter
    }

    private func field(icon: String, placeholder: String, text: Binding<String>, focused: Field, trailing: String?,
                       error: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        let active = focus == focused
        return HStack(spacing: DS.Space.s) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.dsMute)
                .accessibilityHidden(true)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(DS.Font.mono(13, relativeTo: .body))
                .foregroundStyle(.dsText)
                .focused($focus, equals: focused)
                .accessibilityLabel(placeholder)
            if let trailing {
                Text(trailing).font(DS.Font.rowSub).foregroundStyle(error ? DS.Tone.danger.text : .dsMute).lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color.dsField, in: shape)
        .overlay(shape.strokeBorder(error ? DS.Tone.danger.line : (active ? Color.dsAccLine : Color.dsLine),
                                    lineWidth: active || error ? 2 : 1))
    }

    private func option(_ title: String, help: String, isOn: Binding<Bool>, underline: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let on = isOn.wrappedValue
        return Button { isOn.wrappedValue.toggle() } label: {
            Text(title)
                .underline(underline)
                .font(DS.Font.mono(12, relativeTo: .caption))
                .foregroundStyle(on ? Color.dsAccInk : Color.dsMute)
                .frame(width: 30, height: 30)
                .background(on ? Color.dsAcc : Color.dsField, in: shape)
                .overlay(shape.strokeBorder(on ? Color.clear : Color.dsLine, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// «Перейти к строке» (⌘L): плавающее поле, понимает «строка» и «строка:столбец».
package struct GoToLinePanel: View {
    package let lineCount: Int
    package let onGo: (Int, Int) -> Void
    package let onClose: () -> Void
    @State private var input = ""
    @State private var invalid = false
    @FocusState private var focused: Bool

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Перейти к строке")).font(DS.Font.manrope(15, .heavy, relativeTo: .headline)).foregroundStyle(.dsText)
                Spacer()
                Keycap(["⌘", "L"], compact: true)
            }
            HStack(spacing: DS.Space.s) {
                TextField("", text: $input)
                    .textFieldStyle(.plain)
                    .font(DS.Font.mono(14, relativeTo: .body))
                    .foregroundStyle(.dsText)
                    .focused($focused)
                    .onSubmit(go)
                    .accessibilityLabel(L("Строка"))
                    .padding(.horizontal, DS.Space.m)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(Color.dsField, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .strokeBorder(invalid ? DS.Tone.danger.line : Color.dsAccLine, lineWidth: 2))
                Button(L("Перейти"), action: go).buttonStyle(.graphite(.primary, size: .compact))
            }
            Text(invalid ? L("Введите номер строки: 15 или 15:26") : L("Строка 1–%lld, можно со столбцом: 15:26", lineCount))
                .font(DS.Font.rowSub).foregroundStyle(invalid ? DS.Tone.danger.text : .dsMute)
        }
        .frame(width: 360)
        .floating()
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        .onAppear { focused = true }
        .onExitCommand(perform: onClose)
    }

    private func go() {
        guard let location = TextSearch.parseLocation(input), location.line >= 1 else {
            invalid = true
            Feedback.beep()
            return
        }
        onGo(location.line, location.column)
    }
}

extension Notification.Name {
    /// ⌘F при открытой панели — вернуть фокус в поле «Найти».
    package static let editorFocusFind = Notification.Name("MacUtils.editorFocusFind")
}
