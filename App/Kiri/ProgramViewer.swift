import AppKit
import KiriKit
import SwiftUI

/// The symbols of a program or library (`MediaKind.program`): what it is,
/// the libraries it needs, and a list of its functions and data that can be
/// filtered and sorted. The file is only read (`ProgramFile`), off the main
/// thread; nothing of it is loaded or run.
final class ProgramViewer: MediaContent {
    /// How the list was left, for when the tab comes back from hex.
    struct Place {
        var architecture: String
        var filter: SymbolList.Filter
        var sort: SymbolList.Sort
        var selected: String?
    }

    let model = ProgramModel()
    private let root: ProgramView
    private let queue = DispatchQueue(label: "se.hellsoft.kiri.program", qos: .userInitiated)
    private var file: ProgramFile?
    private var reading: Token?
    private var filtering: Token?
    var onDetails: (([String]) -> Void)?
    /// Shows a place of the file in hex.
    var showInHex: ((Int) -> Void)?
    /// Called with how the list is left.
    var onStop: ((Place) -> Void)?
    private var place: Place?

    init(place: Place?) {
        self.place = place
        if let place {
            model.filter = place.filter
            model.sort = place.sort
        }
        root = ProgramView(model: model)
        model.changed = { [weak self] in self?.refresh() }
        model.choose = { [weak self] in self?.read(architecture: $0) }
        root.showInHex = { [weak self] in self?.showInHex?($0) }
    }

    var view: NSView { root }
    var keyView: NSView { root.table }

    func load(_ url: URL) {
        reading?.cancel()
        let token = Token()
        reading = token
        model.url = url
        // (Read again, after a change on disk: the list stays meanwhile.)
        if model.list == nil { model.state = .reading }
        let wanted = model.list == nil ? place?.architecture : model.architecture
        queue.async { [weak self] in
            let result = Result { try ProgramFile(url: url) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !token.isCancelled else { return }
                    switch result {
                    case .success(let file):
                        self.file = file
                        self.model.architectures = file.architectures
                        self.read(architecture: Self.preferred(file.architectures, wanted: wanted))
                    case .failure(let error): self.fail(error)
                    }
                }
            }
        }
    }

    /// The one that was chosen, or else the one this Mac runs.
    private static func preferred(_ architectures: [String], wanted: String?) -> Int {
        if let wanted, let i = architectures.firstIndex(of: wanted) { return i }
        #if arch(arm64)
        return architectures.firstIndex { $0.hasPrefix("arm64") } ?? 0
        #else
        return architectures.firstIndex { $0.hasPrefix("x86_64") } ?? 0
        #endif
    }

    private func fail(_ error: Error) {
        model.state = .failed((error as? ProgramError)?.description ?? error.localizedDescription)
        model.list = nil
        root.update()
        onDetails?([])
    }

    private func read(architecture index: Int) {
        guard let file else { return }
        reading?.cancel()
        let token = Token()
        reading = token
        queue.async { [weak self] in
            let result = Result {
                let image = try file.image(index, isCancelled: { token.isCancelled })
                let names = Demangler.readable(image.symbols, format: file.format, architecture: image.architecture, isCancelled: { token.isCancelled })
                if token.isCancelled { throw CancellationError() }
                return (image, SymbolList(symbols: image.symbols, names: names))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !token.isCancelled else { return }
                    switch result {
                    case .success(let (image, list)): self.show(image, list, architecture: index)
                    case .failure(let error): self.fail(error)
                    }
                }
            }
        }
    }

    private func show(_ image: ProgramImage, _ list: SymbolList, architecture index: Int) {
        model.image = image
        // (The symbols are in the list.)
        model.image?.symbols = []
        model.list = list
        model.index = index
        model.state = .shown
        onDetails?([image.architecture, ProgramText.symbols(list.symbols.count)])
        refresh()
    }

    /// The filter or the order changed.
    private func refresh() {
        guard let list = model.list else { return }
        filtering?.cancel()
        let token = Token(), filter = model.filter, sort = model.sort
        filtering = token
        model.isFiltering = true
        queue.async { [weak self] in
            guard !token.isCancelled else { return }
            let rows = list.rows(filter, sort)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !token.isCancelled else { return }
                    self.model.isFiltering = false
                    self.model.rows = rows
                    self.root.update()
                    if let selected = self.place?.selected { self.root.select(selected) }
                    self.place = nil
                }
            }
        }
    }

    func stop() {
        reading?.cancel()
        filtering?.cancel()
        if model.list != nil {
            onStop?(Place(architecture: model.architecture, filter: model.filter, sort: model.sort, selected: root.selected?.name))
        }
    }

    /// ⌘F: the keyboard goes to the filter.
    func find() { model.focusesFilter += 1 }

    func zoom(_ step: MediaZoom) -> Bool { false }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }

    #if DEBUG || KIRI_SELFTEST
    /// For the self-test.
    var programView: ProgramView { root }
    #endif

    nonisolated private final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }
}

/// How the viewer puts what it knows of symbols.
enum ProgramText {
    static func symbols(_ count: Int) -> String { count == 1 ? "1 symbol" : "\(count.formatted()) symbols" }

    static func kind(_ symbol: ProgramSymbol) -> String {
        switch symbol.kind {
        case .function: "Function"
        case .data: "Data"
        case .unknown: "—"
        }
    }

    static func scope(_ symbol: ProgramSymbol) -> String {
        let library = symbol.library.map { ($0 as NSString).lastPathComponent }
        return switch symbol.scope {
        case .exported: library.map { "Exported, \($0)" } ?? "Exported"
        case .imported: library.map { "From \($0)" } ?? "Imported"
        case .internal: library.map { "Internal, \($0)" } ?? "Internal"
        }
    }

    static func address(_ symbol: ProgramSymbol) -> String {
        symbol.address.map { "0x" + String($0, radix: 16, uppercase: true) } ?? ""
    }
}

@Observable final class ProgramModel {
    enum State: Equatable {
        case reading
        case shown
        case failed(String)
    }

    var state = State.reading
    var url: URL?
    var image: ProgramImage?
    var architectures: [String] = []
    var index = 0
    @ObservationIgnored var list: SymbolList?
    /// The symbols that show, by their number in `list`.
    var rows: [Int32] = []
    var filter = SymbolList.Filter() { didSet { if filter != oldValue { changed?() } } }
    var sort = SymbolList.Sort() { didSet { if sort != oldValue { changed?() } } }
    /// `rows` aren't those of `filter` yet.
    @ObservationIgnored var isFiltering = false
    /// Goes up when the filter field is to have the keyboard.
    var focusesFilter = 0
    @ObservationIgnored var changed: (() -> Void)?
    /// Shows the program for another processor.
    @ObservationIgnored var choose: ((Int) -> Void)?

    var architecture: String { architectures.indices.contains(index) ? architectures[index] : "" }

    /// Why the list is empty, or lacks something; nil when it doesn't.
    var note: String? {
        guard let image, let list else { return nil }
        if image.isCut { return "Only the first \(ProgramFile.symbolLimit.formatted()) symbols are listed." }
        switch image.missing {
        case .stripped: return list.symbols.isEmpty ? "Its symbols were taken out of the file." : "Its internal symbols were taken out of the file."
        case .inPDB: return "Internal symbols of Windows programs are in a separate .pdb file."
        case nil: return nil
        }
    }
}

// MARK: What shows

/// What the program is and the filter, above the list.
private struct ProgramHeader: View {
    @Bindable var model: ProgramModel
    let toList: () -> Void
    @State private var showsLibraries = false
    @FocusState private var filtering: Bool

    var body: some View {
        if let image = model.image, let list = model.list {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(title(image)).font(.honey(.headline, weight: .heavy)).lineLimit(1)
                    if !image.details.isEmpty {
                        Text(image.details.joined(separator: " · ")).font(.honey(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.honeyMuted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if !image.libraries.isEmpty { libraries(image.libraries) }
                    if model.architectures.count > 1 { architectures }
                }
                HStack(spacing: 10) {
                    HoneySearchField("Filter symbols", text: $model.filter.text, focused: $filtering)
                        .frame(minWidth: 140, maxWidth: 340)
                        .onKeyPress(.downArrow) { toList(); return .handled }
                        .onKeyPress(.return) { toList(); return .handled }
                        .onKeyPress(.escape) {
                            if model.filter.text.isEmpty { toList() } else { model.filter.text = "" }
                            return .handled
                        }
                    HoneySegmentedPicker([(value: ProgramSymbol.Scope?.none, label: "All"), (value: .exported, label: "Exported"),
                                          (value: .imported, label: "Imported"), (value: .internal, label: "Internal")],
                                         selection: $model.filter.scope)
                        .accessibilityLabel("Which symbols to show")
                    Spacer(minLength: 0)
                    if model.rows.count != list.symbols.count {
                        Text("\(model.rows.count.formatted()) of \(list.symbols.count.formatted())")
                            .font(.honey(.subheadline, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Color.honeyMuted)
                            .fixedSize()
                    }
                }
                if let note = model.note {
                    Label(note, systemImage: "info.circle").font(.honey(.footnote, weight: .semibold)).foregroundStyle(Color.honeyMuted)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .onChange(of: model.focusesFilter) { filtering = true }
        }
    }

    private func title(_ image: ProgramImage) -> String {
        image.architecture.isEmpty || model.architectures.count > 1 ? image.type : "\(image.type) for \(image.architecture)"
    }

    private var architectures: some View {
        HoneySegmentedPicker(model.architectures.indices.map { (value: $0, label: model.architectures[$0]) },
                             selection: Binding(get: { model.index }, set: { model.choose?($0) }))
            .accessibilityLabel("Processor")
            .help("The file has a program for each of these processors")
    }

    private func libraries(_ libraries: [String]) -> some View {
        Button { showsLibraries.toggle() } label: {
            Label(libraries.count == 1 ? "Needs 1 library" : "Needs \(libraries.count) libraries", systemImage: "books.vertical")
        }
        .buttonStyle(.honeyGlass)
        .popover(isPresented: $showsLibraries, arrowEdge: .bottom) {
            ScrollView {
                Text(libraries.joined(separator: "\n"))
                    .font(.honeyMono(size: 12))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 260, idealWidth: 460, maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The header, the list and, before there is one, what is going on.
final class ProgramView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: ProgramModel
    private var header: NSView = NSView()
    private var message: NSView?
    private let scroll = NSScrollView()
    let table = SymbolTable()
    var showInHex: ((Int) -> Void)?
    private var scale: Double = 0
    private var roomForColumns: CGFloat = 0

    init(model: ProgramModel) {
        self.model = model
        super.init(frame: .zero)
        let host = NSHostingView(rootView: ProgramHeader(model: model, toList: { [weak self] in self?.toList() }))
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentHuggingPriority(.required, for: .vertical)
        header = host

        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 14, height: 0)
        table.gridStyleMask = []
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityLabel("Symbols")
        for (column, title, width) in [(SymbolList.Column.name, "Name", 460.0), (.kind, "Kind", 76), (.scope, "Where", 190), (.address, "Address", 140)] {
            let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(column.rawValue)))
            item.headerCell = SymbolHeaderCell(textCell: title)
            item.width = width
            item.minWidth = 60
            item.resizingMask = column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            table.addTableColumn(item)
        }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(showClickedInHex)
        table.owner = self
        let menu = NSMenu()
        menu.delegate = table
        table.menu = menu

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        // Clear of the status bar.
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 52, right: 0)
        for view in [header, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor), header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(redraw), name: .honeyThemeDidChange, object: nil)
        center.addObserver(self, selector: #selector(redraw), name: .honeyTypefaceDidChange, object: nil)
        center.addObserver(self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
        applyScale()
        update()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    /// The names take the width that the other columns leave.
    override func layout() {
        super.layout()
        let room = scroll.contentSize.width
        guard room != roomForColumns, let name = table.tableColumns.first else { return }
        roomForColumns = room
        let others = table.tableColumns.dropFirst().reduce(0) { $0 + $1.width }
        name.width = max(200, room - others - table.intercellSpacing.width * CGFloat(table.numberOfColumns) - 4)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    @objc private func redraw() {
        table.reloadData()
        table.headerView?.needsDisplay = true
    }

    /// The list is as large as the editor's text.
    /// (Posted on the thread that changed a setting.)
    @objc private nonisolated func defaultsChanged() {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.applyScale() } }
    }

    private func applyScale() {
        let new = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        guard new != scale else { return }
        scale = new
        table.rowHeight = (22 * new).rounded()
        table.reloadData()
    }

    /// The model has other rows, or another state.
    func update() {
        message?.removeFromSuperview()
        message = nil
        let shown = model.state == .shown
        header.isHidden = !shown
        scroll.isHidden = !shown
        switch model.state {
        case .shown: break
        case .reading: add(message: AnyView(ProgressView().controlSize(.small).padding(.bottom, 40).frame(maxWidth: .infinity, maxHeight: .infinity)))
        case .failed(let why):
            add(message: AnyView(ViewerMessage(symbol: FileIcon.program.symbol, title: "Kiri can’t read this program", detail: why,
                                               showInHex: { [weak self] in self?.showInHex?(0) })))
        }
        guard shown else { return }
        let selected = selected
        table.reloadData()
        for column in table.tableColumns {
            (column.headerCell as? SymbolHeaderCell)?.sort = String(model.sort.column.rawValue) == column.identifier.rawValue ? model.sort.ascending : nil
        }
        table.headerView?.needsDisplay = true
        if let selected { select(selected.name) } else { table.scrollRowToVisible(0) }
    }

    private func add(message view: AnyView) {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        message = host
    }

    private func toList() {
        window?.makeFirstResponder(table)
        if table.selectedRow < 0, !model.rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    // MARK: Rows

    func symbol(at row: Int) -> ProgramSymbol? {
        guard let list = model.list, model.rows.indices.contains(row) else { return nil }
        return list.symbols[Int(model.rows[row])]
    }

    private func name(at row: Int) -> String {
        guard let list = model.list, model.rows.indices.contains(row) else { return "" }
        return list.names[Int(model.rows[row])]
    }

    var selected: ProgramSymbol? { symbol(at: lastSelected) }
    /// What was selected before the rows changed. (The table's own is of
    /// the old rows.)
    private var lastSelected: Int { table.numberOfRows == model.rows.count ? table.selectedRow : -1 }

    /// Selects the first symbol of this name, if it shows.
    func select(_ name: String) {
        guard let list = model.list, let row = model.rows.firstIndex(where: { list.symbols[Int($0)].name == name }) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let symbol = symbol(at: row), let raw = Int(tableColumn.identifier.rawValue), let column = SymbolList.Column(rawValue: raw)
        else { return nil }
        let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? SymbolCell ?? SymbolCell(column, tableColumn.identifier)
        let field = cell.label
        let isMono = column == .name || column == .address
        field.font = isMono ? EditorFont.font("", size: 12 * scale) : .honey(size: 12 * scale, weight: .semibold)
        field.textColor = .honey(column == .name ? Honey.fg : Honey.fgMuted)
        switch column {
        case .name:
            field.stringValue = name(at: row)
            field.toolTip = field.stringValue == symbol.name ? symbol.name : field.stringValue + "\n\n" + symbol.name
        case .kind: field.stringValue = ProgramText.kind(symbol)
        case .scope:
            field.stringValue = ProgramText.scope(symbol)
            field.toolTip = symbol.library
        case .address: field.stringValue = ProgramText.address(symbol)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SymbolRowView() }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let raw = Int(tableColumn.identifier.rawValue), let column = SymbolList.Column(rawValue: raw) else { return }
        model.sort = SymbolList.Sort(column: column, ascending: model.sort.column == column ? !model.sort.ascending : true)
    }

    // MARK: What can be done with a symbol

    /// The rows a menu or a key is about: the selected ones, or the one
    /// that was clicked beside them.
    private func targets(clicked: Bool) -> [Int] {
        let row = table.clickedRow
        if clicked, row >= 0, !table.selectedRowIndexes.contains(row) { return [row] }
        return Array(table.selectedRowIndexes)
    }

    @objc private func showClickedInHex() {
        guard table.clickedRow >= 0 else { return }
        showInHex(row: table.clickedRow)
    }

    func showInHex(row: Int) {
        guard let place = symbol(at: row)?.fileOffset else { NSSound.beep(); return }
        showInHex?(place)
    }

    enum CopiedPart { case name, raw, address }

    func copy(_ part: CopiedPart, clicked: Bool) {
        let lines = targets(clicked: clicked).compactMap { row -> String? in
            switch part {
            case .name: name(at: row)
            case .raw: symbol(at: row)?.name
            case .address: symbol(at: row).map(ProgramText.address)
            }
        }
        guard !lines.isEmpty else { NSSound.beep(); return }
        Self.board.clearContents()
        Self.board.setString(lines.joined(separator: "\n"), forType: .string)
    }

    /// (A self-test has its own.)
    static var board = NSPasteboard.general

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let rows = targets(clicked: true)
        guard let row = rows.first, let symbol = symbol(at: row) else { return }
        func add(_ title: String, _ action: Selector, _ isOn: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = isOn
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        add(rows.count > 1 ? "Copy Names" : "Copy Name", #selector(copyNames))
        if rows.count > 1 || symbol.name != name(at: row) {
            add(rows.count > 1 ? "Copy Names As in the File" : "Copy Name As in the File", #selector(copyRawNames))
        }
        add(rows.count > 1 ? "Copy Addresses" : "Copy Address", #selector(copyAddresses), symbol.address != nil)
        menu.addItem(.separator())
        add("Show in Hex", #selector(showMenuInHex), rows.count == 1 && symbol.fileOffset != nil)
    }

    @objc private func copyNames() { copy(.name, clicked: true) }
    @objc private func copyRawNames() { copy(.raw, clicked: true) }
    @objc private func copyAddresses() { copy(.address, clicked: true) }
    @objc private func showMenuInHex() { if let row = targets(clicked: true).first { showInHex(row: row) } }
}

/// The list: ⌘C copies the names, Return shows a symbol in hex.
final class SymbolTable: NSTableView, NSMenuDelegate {
    weak var owner: ProgramView?

    @objc func copy(_ sender: Any?) { owner?.copy(.name, clicked: false) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? !selectedRowIndexes.isEmpty : super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r", selectedRow >= 0 { owner?.showInHex(row: selectedRow) } else { super.keyDown(with: event) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { owner?.fill(menu) }
}

/// A text of the list, in the middle of its row.
private final class SymbolCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(_ column: SymbolList.Column, _ identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor), label.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     label.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }
}

/// The selection in the colors of the theme.
private final class SymbolRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.honey(isEmphasized ? Honey.selection : Honey.surface2).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    // (The text keeps its color: the selection is as light as the paper.)
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// The name of a column, with an arrow where the list is sorted by it.
private final class SymbolHeaderCell: NSTableHeaderCell {
    var sort: Bool?

    override func draw(withFrame frame: NSRect, in view: NSView) {
        NSColor.honey(Honey.surface).setFill()
        frame.fill()
        let ink = NSColor.honey(sort == nil ? Honey.fgMuted : Honey.accentInk)
        let title = stringValue.uppercased() + (sort.map { $0 ? "  ↑" : "  ↓" } ?? "")
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.honey(size: 11, weight: .bold), .foregroundColor: ink, .kern: 0.7])
        text.draw(at: NSPoint(x: frame.minX + 9, y: frame.midY - text.size().height / 2))
        NSColor.honey(Honey.line).setFill()
        NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill()
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) { draw(withFrame: cellFrame, in: controlView) }
}
