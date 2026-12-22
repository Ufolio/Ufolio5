import AppKit

/// What the live search results under the address field are drawn with (SuggestionsController, in AddressBar.swift, fills
/// them): a large first row showing what Return does, then your tabs and pages, then the search engine's suggestions.
enum SuggestionRow {
    /// A section's name: never picked.
    case heading(String)
    /// The first suggestion, large: what Return does (an answer, an address, a search).
    case top(Int)
    /// The suggestion at this place in the list.
    case pick(Int)

    /// The suggestion a row shows (nil: a heading).
    var item: Int? {
        switch self {
        case .heading: nil
        case .top(let i), .pick(let i): i
        }
    }

    /// The list in sections. The first suggestion stands alone at the top; an address's "search for it instead" comes
    /// straight after it, under no heading. Looking in one place only (`scope`), every row is alike under that place's name.
    static func rows(for items: [Suggestion], query: String, engine: String, scope: String? = nil) -> [SuggestionRow] {
        if let scope {
            return items.isEmpty ? [] : [.heading(scope)] + items.indices.map { .pick($0) }
        }
        var rows: [SuggestionRow] = []
        var section = ""
        for (i, item) in items.enumerated() {
            if i == 0 { rows.append(.top(0)); continue }
            let name = item.kind == .search && item.text == query ? ""
                : item.isPage ? "Your tabs and pages" : "\(engine) suggestions"
            if name != section, !name.isEmpty { rows.append(.heading(name)) }
            section = name
            rows.append(.pick(i))
        }
        return rows
    }

    var height: CGFloat {
        switch self {
        case .heading: 26
        case .top: 52
        case .pick: 34
        }
    }
    /// Between rows.
    static let spacing: CGFloat = 2
    /// Round the list, inside the panel.
    static let inset: CGFloat = 6
    /// The highlight's corners: the panel's own, and the preview card's beside it.
    static let corner = Design.Radius.item
}

/// The list, saying which row the pointer moves over (-1: none). Told by the pointer moving, not by a row coming up under
/// one at rest: typing redraws the rows, and whichever landed under the pointer lit up.
final class SuggestionTable: NSTableView {
    var onHover: (Int) -> Void = { _ in }
    /// The mouse goes down on the list.
    var onPress: () -> Void = {}
    override func mouseDown(with event: NSEvent) { onPress(); super.mouseDown(with: event) }
    private var pointerArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        pointerArea = area
        addTrackingArea(area)
    }
    override func mouseMoved(with event: NSEvent) { onHover(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { onHover(-1) }
}

/// The frosted panel, with a hairline edge that follows light and dark.
final class SuggestionPanelView: NSVisualEffectView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .menu
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Design.Radius.panel
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        colourEdge()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colourEdge()
    }
    private func colourEdge() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor.separatorColor.cgColor }
    }
}

/// A row's highlight: `lit` for the one Return opens, fainter under the pointer. Never the accent colour, as the tabs'.
final class SuggestionRowView: NSTableRowView {
    static let id = NSUserInterfaceItemIdentifier("suggestionRow")
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }
    var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isEmphasized: Bool { get { false } set {} }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {}   // `lit` says it all
    override func drawBackground(in dirtyRect: NSRect) {
        guard lit || hovering else { return }
        Design.fill(lit ? .selected : .hover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: SuggestionRow.corner, yRadius: SuggestionRow.corner).fill()
    }
}

/// A small rounded shape behind a symbol or a word, drawn afresh so it follows light and dark.
private class SuggestionPlate: NSView {
    private let radius: CGFloat
    private let outlined: Bool
    init(radius: CGFloat, outlined: Bool) {
        self.radius = radius
        self.outlined = outlined
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if outlined {
            NSColor.tertiaryLabelColor.setStroke()
            shape.lineWidth = 0.5
            shape.stroke()
        } else {
            Design.fill(.iconHover).setFill()
            shape.fill()
        }
    }
}

/// A word in a fine outline: "Return", "Switch to tab".
private final class SuggestionChip: SuggestionPlate {
    init(_ text: String) {
        super.init(radius: 6, outlined: true)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        label.setContentCompressionResistancePriority(.required, for: .horizontal)   // the title narrows, never this
        label.setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// One line that gives way, cut off with "…", to what's beside it.
@MainActor
private func suggestionLine(_ font: NSFont) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = font
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.cell?.usesSingleLineMode = true
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.setContentHuggingPriority(.init(1), for: .horizontal)
    return label
}

/// A section's name.
final class SuggestionHeadingCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("suggestionHeading")
    private let label = suggestionLine(.systemFont(ofSize: 11, weight: .medium))

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ name: String) { label.stringValue = name }
}

/// The first row: what you typed, and what Return does with it.
final class SuggestionTopCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("suggestionTop")
    private let icon = NSImageView()
    private let title = suggestionLine(.systemFont(ofSize: 15, weight: .medium))
    private let detail = suggestionLine(.systemFont(ofSize: 12))
    private let key = SuggestionChip("Return")
    /// Return opens this row (not one picked with the arrows).
    var takesReturn = true { didSet { key.isHidden = !takesReturn } }

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        detail.textColor = .secondaryLabelColor
        icon.contentTintColor = .labelColor
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false
        let tile = SuggestionPlate(radius: Design.Radius.control(32), outlined: false)
        tile.addSubview(icon)
        let words = NSStackView(views: [title, detail])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        let stack = NSStackView(views: [tile, words, key])
        stack.distribution = .fill   // the words take the room, so "Return" sits at the end
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        textField = title
        let end = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        end.priority = .init(999)   // a cell has no width until the table places it
        NSLayoutConstraint.activate([
            end,
            tile.widthAnchor.constraint(equalToConstant: 32),
            tile.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            title.widthAnchor.constraint(equalTo: words.widthAnchor),
            detail.widthAnchor.constraint(equalTo: words.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, detail: String, image: NSImage) {
        title.stringValue = text
        self.detail.stringValue = detail
        icon.image = image
    }
}

/// Every other row: the site's icon (or a magnifying glass), the line, and for a page where it is and how you know it.
final class SuggestionCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("suggestion")
    private let icon = NSImageView()
    private let label = suggestionLine(.systemFont(ofSize: NSFont.systemFontSize))
    private let detail = suggestionLine(.systemFont(ofSize: 12))
    private let mark = NSImageView()
    private let chip = SuggestionChip("Switch to tab")

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        icon.contentTintColor = .secondaryLabelColor
        icon.wantsLayer = true
        icon.layer?.cornerRadius = Design.Radius.favicon   // site icons, as in the tabs
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        mark.contentTintColor = .secondaryLabelColor
        mark.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        // The site keeps its place while the title gives way, and one too long loses its start: its end is the real site.
        detail.lineBreakMode = .byTruncatingHead
        detail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentHuggingPriority(.required, for: .horizontal)
        let stack = NSStackView(views: [icon, label, detail, mark, chip])
        stack.distribution = .fill   // the line takes the room, so what follows sits at the end
        stack.spacing = 8
        stack.setCustomSpacing(10, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        textField = label
        let end = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        end.priority = .init(999)   // a cell has no width until the table places it
        NSLayoutConstraint.activate([
            end,
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            mark.widthAnchor.constraint(equalToConstant: 14),
            detail.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, multiplier: 0.45),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `strong`: the part of the line that stands out; the rest is grey if `quietRest`.
    func show(_ text: String, strong: NSRange?, quietRest: Bool = false, image: NSImage, detail: String = "", mark: NSImage? = nil, switches: Bool = false) {
        icon.image = image
        // Styled text ignores the field's own font and truncation, so both are given.
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail
        let size = NSFont.systemFontSize
        let line = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size), .paragraphStyle: oneLine,
            .foregroundColor: quietRest && strong != nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ])
        if let strong { line.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.labelColor], range: strong) }
        label.attributedStringValue = line
        self.detail.stringValue = detail
        self.detail.isHidden = detail.isEmpty
        self.mark.image = mark
        self.mark.isHidden = mark == nil
        chip.isHidden = !switches
    }
}
