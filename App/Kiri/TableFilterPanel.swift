import AppKit
import KiriKit
import SwiftUI

/// What the filter panel shows of one column.
@Observable final class TableFilterModel {
    var column = 0
    /// The column's name.
    var title = ""
    var format = ColumnFormat()
    var sort: TableSort?
    var draft = TableConditionDraft()
    var choice = TableValueChoice.everything
    var search = ""
    /// The values that the search finds; nil until they are read.
    var list: TableValueList?
    /// The rows that the list has room for: as many as it had values when
    /// the panel opened, so that a search leaves the panel's size alone.
    var listRows = 0

    /// How high the panel can get.
    var room = 400.0
    /// Where the card is in its host.
    var card = CGRect.zero
    /// Bumped to put the keyboard in the search field.
    var focusRequest = 0
    /// Bumped by a theme change, so the colors are looked up again.
    var theme = 0

    var isFiltered: Bool { draft.condition(in: format) != nil || choice != .everything }
}

/// The filter of a column: a card under its header's button, over the rows,
/// with the sort, one condition, and a list of the column's values to tick.
/// All that is done in it applies at once (`TablePreview`). It goes with
/// Escape, Return, a click outside it, or when the keyboard goes elsewhere.
final class TableFilterPanel {
    let model = TableFilterModel()
    private weak var table: TableView?
    private var host: TableFilterHost?
    private var clicks: Any?
    private var keyboard: NSKeyValueObservation?
    /// The keyboard has been in the panel.
    private var hadKeyboard = false
    /// What had it before.
    private weak var before: NSView?
    private var listing: LargeFileViewer.Token?
    nonisolated(unsafe) private var themeObserver: NSObjectProtocol?

    private var owner: TablePreview? { table?.owner }
    /// The column that it shows, while it is open.
    var column: Int? { host == nil ? nil : model.column }

    /// Between the card and the edges of the table.
    private static let margin: CGFloat = 8

    init(table: TableView) {
        self.table = table
        themeObserver = NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.model.theme += 1 }
        }
    }

    deinit { themeObserver.map(NotificationCenter.default.removeObserver) }

    // MARK: Opening and closing

    func open(_ column: Int) {
        guard let table, let content = table.content, content.formats.indices.contains(column) else { return }
        let wasOpen = self.column != nil
        if !wasOpen { before = table.window?.firstResponder as? NSView }
        table.reveal(column: column)
        model.column = column
        model.title = content.spokenTitle(ofColumn: column)
        model.format = content.formats[column]
        model.search = ""
        model.list = nil
        model.listRows = 0
        arrangementChanged()
        let host = self.host ?? makeHost()
        self.host = host
        hadKeyboard = false
        table.addSubview(host)
        place()
        if !wasOpen {
            watch(table)
            arrive(host)
        }
        table.header.needsDisplay = true
        readList()
        model.focusRequest += 1
    }

    /// Takes it away. The keyboard goes back to where it was, unless it
    /// has gone somewhere else.
    func close() {
        guard let host, let table, column != nil else { return }
        clicks.map(NSEvent.removeMonitor)
        clicks = nil
        keyboard = nil
        listing?.cancel()
        listing = nil
        let window = host.window
        if let view = window?.firstResponder as? NSView, view.isDescendant(of: host) {
            window?.makeFirstResponder(before.flatMap { $0.window === window && $0.isDescendant(of: table) ? $0 : nil } ?? table.body)
        }
        host.removeFromSuperview()
        self.host = nil
        table.header.needsDisplay = true
        owner?.forgetColumns()
    }

    private func watch(_ table: TableView) {
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.clicked(event) }
            return event
        }
        keyboard = table.window?.observe(\.firstResponder) { [weak self] _, _ in
            // (Between two fields it is nowhere for a moment.)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.keyboardMoved() } }
        }
    }

    /// A click outside closes it, and does what it does there. (Its own
    /// button closes it by itself. A menu's windows are not the app's.)
    func clicked(_ event: NSEvent) {
        guard let host, let table, let window = event.window else { return }
        if window === host.window {
            guard !host.covers(host.convert(event.locationInWindow, from: nil)),
                  table.header.buttonColumn(at: table.header.convert(event.locationInWindow, from: nil)) != column else { return }
            close()
        } else if window is DocumentNSWindow {
            close()
        }
    }

    private func keyboardMoved() {
        guard let host, column != nil, let view = host.window?.firstResponder as? NSView else { return }
        if view.isDescendant(of: host) {
            hadKeyboard = true
        } else if hadKeyboard {
            close()
        }
    }

    /// Under the button of its column, as far as there is room.
    func place() {
        guard let table, let host, column != nil else { return }
        let button = table.header.button(ofColumn: model.column), top = table.header.frame.maxY + 2
        let width = TableFilterView.width + 2 * TableFilterView.shadow
        let least = Self.margin - TableFilterView.shadow
        let x = max(least, min(button.maxX + 4 - TableFilterView.width - TableFilterView.shadow, table.bounds.width - width - least))
        // (Clear of the status bar, which lies over the panel.)
        let height = table.bounds.height - top
        model.room = max(80, height - table.scroll.contentInsets.bottom - Self.margin)
        let frame = NSRect(x: x.rounded(), y: top, width: width, height: max(80, height))
        if host.frame != frame { host.frame = frame }
    }

    /// It comes in as the peek of a change does: a quick fade and a small
    /// drop; with less motion the fade alone, with Motion off at once.
    private func arrive(_ host: NSView) {
        let motion = Self.motion
        guard !motion.off else { return }
        let end = host.frame.origin
        host.alphaValue = 0
        if !motion.reduced { host.setFrameOrigin(NSPoint(x: end.x, y: end.y - 4)) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Honey.quick
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            host.animator().alphaValue = 1
            if !motion.reduced { host.animator().setFrameOrigin(end) }
        }
    }

    private static var appearance: HoneyAppearance {
        HoneyAppearance(motion: UserDefaults.standard.string(forKey: Prefs.motionKey).flatMap(HoneyMotionLevel.init(rawValue:)) ?? .system)
    }

    private static var motion: HoneyMotion {
        HoneyMotion(appearance, systemReduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func makeHost() -> TableFilterHost {
        let view = TableFilterView(model: model, panel: self).environment(\.honeyAppearance, Self.appearance)
        let host = TableFilterHost(rootView: AnyView(view))
        host.model = model
        host.onEscape = { [weak self] in self?.close() }
        host.sizingOptions = []
        return host
    }

    // MARK: What it does

    /// The text was read again: the values may be other ones.
    func contentChanged() {
        guard let column, let content = table?.content, content.formats.indices.contains(column) else { return close() }
        model.format = content.formats[column]
        arrangementChanged()
        readList()
    }

    /// Shows the sort and the filter of the column as they are now.
    func arrangementChanged() {
        guard let owner else { return }
        model.sort = owner.sort
        model.draft = owner.draft(ofColumn: model.column)
        model.choice = owner.choice(ofColumn: model.column)
    }

    /// Sorting is all there is to it: the rows show at once.
    func sort(ascending: Bool) {
        owner?.setSort(TableSort(column: model.column, ascending: ascending))
        close()
    }

    func draftChanged() { owner?.setDraft(model.draft, ofColumn: model.column) }

    func tick(_ value: TableValue, _ on: Bool) {
        model.choice.set(value, ticked: on)
        owner?.setChoice(model.choice, ofColumn: model.column)
    }

    /// All and None: the values that the search finds.
    func tickAll(_ on: Bool) { owner?.setChoice(ofColumn: model.column, search: model.search, ticked: on) }

    func clear() {
        owner?.clearFilter(ofColumn: model.column)
        arrangementChanged()
    }

    /// The values are read and sorted off the main thread.
    func readList() {
        listing?.cancel()
        listing = nil
        guard let owner, let content = table?.content else { return }
        let token = LargeFileViewer.Token()
        listing = token
        let column = model.column, search = model.search, filters = owner.arrangement.filters
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let list = content.columns.values(of: column, filters: filters, search: search, isCancelled: { token.isCancelled }) else { return }
            await self?.read(list, token)
        }
    }

    private func read(_ list: TableValueList, _ token: LargeFileViewer.Token) {
        guard listing === token else { return }
        listing = nil
        model.list = list
        model.listRows = max(model.listRows, list.entries.count)
    }

    /// Its list shows the values that the search finds.
    var isSettled: Bool { listing == nil }
}

/// Where the panel is, over the table: it takes only the clicks on the card.
final class TableFilterHost: NSHostingView<AnyView> {
    var model: TableFilterModel?
    var onEscape: (() -> Void)?

    // Escape closes the panel whatever has the keyboard in it. (Not as
    // `escapeCloses`: SwiftUI keeps that key for up to a second after the
    // view is gone, and then it does nothing in the table.)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isComposing = (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
        guard event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1B}", !isComposing, let onEscape else {
            return super.performKeyEquivalent(with: event)
        }
        onEscape()
        return true
    }

    func covers(_ point: NSPoint) -> Bool { model?.card.contains(point) == true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        covers(convert(point, from: superview)) ? super.hitTest(point) : nil
    }
}

struct TableFilterView: View {
    @Bindable var model: TableFilterModel
    weak var panel: TableFilterPanel?

    static let width: CGFloat = 268
    /// Room for the card's shadow.
    static let shadow: CGFloat = 14
    private static let rowHeight: CGFloat = 26
    private static let mostRows = 9

    private enum Stop: Hashable { case first, second, search, list }
    @FocusState private var focus: Stop?
    /// The value that the keyboard is on.
    @State private var current = 0
    @State private var hovered: Int?
    /// The heights of what is over and under the list, which gets the rest
    /// of the room.
    @State private var above: CGFloat = 210
    @State private var below: CGFloat = 10

    var body: some View {
        VStack(spacing: 0) {
            card
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.shadow)
        .coordinateSpace(.named("host"))
        // (Drawn again with a theme's colors when the theme changes.)
        .id(model.theme)
        .onChange(of: model.focusRequest, initial: true) {
            current = 0
            // (Once it is laid out: until then the list would get it.)
            DispatchQueue.main.async { focus = .search }
        }
        .onChange(of: model.search) {
            current = 0
            panel?.readList()
        }
        .onChange(of: model.draft) { panel?.draftChanged() }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.card.value, style: .continuous)
        // In a low window what is in the card scrolls. (Always in the same
        // scroll view: another view would take the keyboard from its field
        // when a list of another length arrives.)
        return ScrollViewReader { scroll in
            ScrollView(.vertical) { contents }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: focus) { if let focus { scroll.scrollTo(focus) } }
        }
        .frame(height: min(above + listHeight + below, model.room))
        .background(Color.honeySurface, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.honeyLine))
        .compositingGroup()
        .shadow(color: .black.opacity(0.16), radius: 9, y: 3)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("host")) } action: { model.card = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter by \(model.title)")
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                sorts.padding(6)
                line
                condition.padding(10)
                line
                valueControls.padding(EdgeInsets(top: 10, leading: 10, bottom: 8, trailing: 10))
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { above = $0 }
            list.padding(.horizontal, 10).id(Stop.list)
            VStack(alignment: .leading, spacing: 0) {
                if let list = model.list, list.total > list.entries.count {
                    Text("The first \(list.entries.count.formatted()) of \(list.total.formatted()) values. Search to find the others.")
                        .font(.honey(.caption))
                        .foregroundStyle(Color.honeyMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(EdgeInsets(top: 8, leading: 10, bottom: 0, trailing: 10))
                }
            }
            .padding(.bottom, 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { below = $0 }
        }
    }

    private var listHeight: CGFloat {
        let rows = CGFloat(min(max(model.listRows, 3), Self.mostRows))
        return max(3 * Self.rowHeight, min(rows * Self.rowHeight, model.room - above - below))
    }

    private var line: some View { Rectangle().fill(Color.honeyLine).frame(height: 1) }

    // MARK: Sort

    private var sorts: some View {
        VStack(spacing: 0) {
            sortButton("Sort A to Z", "arrow.up", ascending: true)
            sortButton("Sort Z to A", "arrow.down", ascending: false)
        }
    }

    private func sortButton(_ title: String, _ symbol: String, ascending: Bool) -> some View {
        let isOn = model.sort == TableSort(column: model.column, ascending: ascending)
        return Button { panel?.sort(ascending: ascending) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.honeyMuted).frame(width: 14)
                Text(title)
                Spacer(minLength: 0)
                if isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Color.honeyAccentInk) }
            }
        }
        .buttonStyle(FilterRowStyle())
        .modifier(BarFocusRing())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Condition

    private var condition: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                // Numbers first in a column of numbers.
                kinds([.none])
                if model.format.isNumeric { kinds(TableConditionDraft.Kind.numbers) }
                kinds(TableConditionDraft.Kind.texts)
                if !model.format.isNumeric { kinds(TableConditionDraft.Kind.numbers) }
                kinds(TableConditionDraft.Kind.blanks)
            } label: {
                HStack(spacing: 6) {
                    Text(model.draft.kind.title).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.honeyMuted)
                }
                .font(.honey(.subheadline, weight: .semibold))
                .foregroundStyle(model.draft.kind == .none ? Color.honeyMuted : Color.honeyFg)
                .modifier(FilterWell(isFocused: false))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .modifier(BarFocusRing())
            .accessibilityRepresentation {
                Menu("Condition, \(model.draft.kind.title)") {
                    ForEach(TableConditionDraft.Kind.allCases, id: \.self) { kind in Button(kind.title) { pick(kind) } }
                }
            }
            if model.draft.kind.fields > 0 {
                HStack(spacing: 6) {
                    field(model.draft.fields == 2 ? "From" : model.draft.kind.isNumber ? "Number" : "Text", $model.draft.first, .first)
                    if model.draft.fields == 2 {
                        Text("and").font(.honey(.footnote)).foregroundStyle(Color.honeyMuted)
                        field("To", $model.draft.second, .second)
                    }
                }
                if model.draft.isWrong(model.draft.first, in: model.format)
                    || model.draft.fields == 2 && model.draft.isWrong(model.draft.second, in: model.format) {
                    Text("That is not a number")
                        .font(.honey(.caption, weight: .semibold))
                        .foregroundStyle(Color.honeyDanger)
                }
            }
        }
    }

    private func kinds(_ kinds: [TableConditionDraft.Kind]) -> some View {
        // (`set: pick` crashes the compiler of Xcode 26.6.)
        Picker("Condition", selection: Binding(get: { model.draft.kind }, set: { pick($0) })) {
            ForEach(kinds, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    /// Picks a condition, and puts the keyboard where it is filled in.
    private func pick(_ kind: TableConditionDraft.Kind) {
        model.draft.kind = kind
        guard kind.fields > 0 else { return }
        DispatchQueue.main.async { focus = .first }
    }

    private func field(_ prompt: String, _ text: Binding<String>, _ stop: Stop) -> some View {
        FilterField(prompt: prompt, text: text)
            .focused($focus, equals: stop)
            .onKeyPress(phases: .down) { tab($0, from: stop) }
            .onSubmit { panel?.close() }
            .accessibilityLabel(prompt)
            .modifier(FilterWell(isFocused: focus == stop, isWrong: model.draft.isWrong(text.wrappedValue, in: model.format)))
            .id(stop)
    }

    // MARK: Values

    private var valueControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(focus == .search ? Color.honeyAccentInk : Color.honeyMuted)
                    .accessibilityHidden(true)
                FilterField(prompt: "Search values", text: $model.search)
                    .focused($focus, equals: .search)
                    .onKeyPress(.downArrow) { focus = .list; return .handled }
                    .onKeyPress(phases: .down) { tab($0, from: .search) }
                    .onSubmit { panel?.close() }
                    .accessibilityLabel("Search values")
            }
            .modifier(FilterWell(isFocused: focus == .search))
            .id(Stop.search)
            HStack(spacing: 6) {
                Button("All") { panel?.tickAll(true) }
                    .buttonStyle(BarButtonStyle(filled: true))
                    .modifier(BarFocusRing())
                    .help(model.search.isEmpty ? "Show the rows with any value" : "Tick the values that the search finds")
                Button("None") { panel?.tickAll(false) }
                    .buttonStyle(BarButtonStyle(filled: true))
                    .modifier(BarFocusRing())
                    .help(model.search.isEmpty ? "Tick no value" : "Take the tick from the values that the search finds")
                Spacer(minLength: 0)
                Button("Clear Filter") { panel?.clear() }
                    .buttonStyle(BarButtonStyle(filled: true))
                    .modifier(BarFocusRing())
                    .disabled(!model.isFiltered)
                    .help("Take the condition and the ticks of this column away")
            }
        }
    }

    private var entries: [TableValueList.Entry] { model.list?.entries ?? [] }

    private var list: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous)
        let entries = entries
        return ScrollViewReader { scroll in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(entries.indices, id: \.self) { row(entries[$0], $0) }
                }
            }
            .onChange(of: current) { if focus == .list { scroll.scrollTo(current) } }
            .onChange(of: model.search) { scroll.scrollTo(0, anchor: .top) }
        }
        .frame(height: listHeight)
        .overlay {
            if model.list?.total == 0 {
                Text("No values").font(.honey(.footnote)).foregroundStyle(Color.honeyMuted)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(focus == .list ? Color.honeyFocus : Color.honeyLine, lineWidth: focus == .list ? 2 : 1).allowsHitTesting(false) }
        .focusable()
        .focused($focus, equals: .list)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            if current == 0 { focus = .search } else { go(to: current - 1) }
            return .handled
        }
        .onKeyPress(.downArrow) { go(to: current + 1); return .handled }
        .onKeyPress(.home) { go(to: 0); return .handled }
        .onKeyPress(.end) { go(to: entries.count - 1); return .handled }
        .onKeyPress(.space) {
            guard entries.indices.contains(current) else { return .ignored }
            let value = entries[current].value
            panel?.tick(value, !model.choice.has(value))
            return .handled
        }
        .onKeyPress(.return) { panel?.close(); return .handled }
        .onKeyPress(phases: .down) { tab($0, from: .list) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Values")
    }

    private func go(to index: Int) { current = max(0, min(index, entries.count - 1)) }

    private func row(_ entry: TableValueList.Entry, _ index: Int) -> some View {
        let isOn = model.choice.has(entry.value), hasKeyboard = focus == .list && current == index
        // (A cell can be a whole document.)
        let text = entry.value.isEmpty ? TableColumn.emptyName : String(entry.value.text.prefix(200))
        return HStack(spacing: 8) {
            FilterTick(isOn: isOn)
            Text(text)
                .font(.honey(.subheadline))
                .foregroundStyle(entry.value.isEmpty ? Color.honeyMuted : Color.honeyFg)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(entry.count.formatted())
                .font(.honey(.caption))
                .monospacedDigit()
                .foregroundStyle(Color.honeyMuted)
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(hasKeyboard ? Color.honeySurface3 : hovered == index ? Color.honeySurface2 : .clear)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? index : hovered == index ? nil : hovered }
        .onTapGesture {
            current = index
            panel?.tick(entry.value, !isOn)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text), \(entry.count.formatted()) \(entry.count == 1 ? "row" : "rows")")
        .accessibilityValue(isOn ? "on" : "off")
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityAction { panel?.tick(entry.value, !isOn) }
    }

    // MARK: Tab

    /// Tab and ⇧Tab between the fields and the list. With Full Keyboard
    /// Access the menu and the buttons are stops as well, and the system
    /// goes through them all; without it the keyboard goes round in here.
    private func tab(_ press: KeyPress, from stop: Stop) -> KeyPress.Result {
        // ⇧Tab arrives as the back-tab character.
        let back = press.key == KeyEquivalent("\u{19}") || press.key == .tab && press.modifiers.contains(.shift)
        guard back || press.key == .tab, !NSApp.isFullKeyboardAccessEnabled else { return .ignored }
        let stops = [Stop.first, .second].prefix(model.draft.kind.fields) + [.search, .list]
        guard let at = stops.firstIndex(of: stop) else { return .ignored }
        focus = stops[(at + (back ? stops.count - 1 : 1)) % stops.count]
        return .handled
    }
}

private extension TableConditionDraft {
    var fields: Int { kind.fields }
}

/// The box of a value: amber with a tick, or empty.
private struct FilterTick: View {
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape.fill(isOn ? Color.honeyAccent : .clear)
            .overlay { shape.strokeBorder(isOn ? .clear : Color.honeyMuted, lineWidth: 1.25) }
            .overlay {
                if isOn { Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(Color.honeyAccentFg) }
            }
            .frame(width: 14, height: 14)
    }
}

/// A field's text, in the panel's size.
private struct FilterField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        TextField(prompt, text: $text).textFieldStyle(.plain).font(.honey(.subheadline))
    }
}

/// The place of a field in the panel, with the focus ring while the
/// keyboard is in it.
private struct FilterWell: ViewModifier {
    let isFocused: Bool
    var isWrong = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous)
        content
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
            .background(Color.honeySurface2.opacity(0.5), in: shape)
            .overlay {
                shape.strokeBorder(isFocused ? Color.honeyFocus : isWrong ? Color.honeyDanger : Color.honeyLine, lineWidth: isFocused ? 2 : 1)
            }
    }
}

/// A row of the panel that does something: a fill under the pointer.
private struct FilterRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.honey(.subheadline, weight: .semibold))
            .foregroundStyle(Color.honeyFg)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(configuration.isPressed ? Color.honeySurface3 : hovering ? Color.honeySurface2 : .clear,
                        in: RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// In place of the rows, when none passes the filters.
struct TableNoRows: View {
    let clear: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("No rows match the filters")
                .font(.honey(.headline, weight: .bold))
                .foregroundStyle(Color.honeyFg)
            Button("Clear Filters", action: clear).buttonStyle(.honeyGlass)
        }
        .padding(12)
        .fixedSize()
    }
}
