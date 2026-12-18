/**
 * [INPUT]: AppKit NSSplitViewController/NSSplitViewItem、SettingsSection 定义与各设置页内容视图
 * [OUTPUT]: 原生 macOS 液态玻璃侧边栏控制器（sourceList NSTableView）、自适应卡片与统一页面外壳
 * [POS]: 承载 FocusKey 四分区设置窗口的液态玻璃导航外观、浅深色自适应与内容滚动容器，兼容 macOS 14+ 并在 macOS 26 自动呈现浮动液态玻璃侧边栏
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

enum SettingsSection: Int, CaseIterable {
    case general
    case launcher
    case keyboard
    case screenKey

    var title: String {
        switch self {
        case .general: return "通用"
        case .launcher: return "快捷启动"
        case .keyboard: return "键盘增强"
        case .screenKey: return "按键显示"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "管理开机启动、系统权限与版本更新"
        case .launcher: return "为常用应用绑定全局快捷键，部分聊天应用支持自动聚焦输入框"
        case .keyboard: return "配置 Caps Lock、右 Option 修饰键与 Vim 方向导航"
        case .screenKey: return "在屏幕浮层短暂显示按下的组合键与点击，纯内存运行不记录输入"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .launcher: return "square.grid.2x2"
        case .keyboard: return "keyboard"
        case .screenKey: return "command.square"
        }
    }
}

enum SettingsLayout {
    static let sidebarWidth: CGFloat = 212
    static let contentWidth: CGFloat = 504
    static let horizontalPadding: CGFloat = 24
    static let detailWidth: CGFloat = contentWidth + horizontalPadding * 2
    static let windowWidth: CGFloat = sidebarWidth + detailWidth
    static let windowHeight: CGFloat = 564
    static let headerHeight: CGFloat = 76
    static let topPadding: CGFloat = 18
    static let bottomPadding: CGFloat = 22
}

class TopDownView: NSView {
    override var isFlipped: Bool { true }

    func divider(_ y: CGFloat, inset: CGFloat, trailingInset: CGFloat = 16) {
        let line = NSBox(frame: NSRect(x: inset, y: y, width: bounds.width - inset - trailingInset, height: 1))
        line.boxType = .separator
        addSubview(line)
    }
}

// --- 随系统浅色/深色外观即时刷新背景色 ---
class AdaptiveBackgroundView: TopDownView {
    var backgroundColor: NSColor = .windowBackgroundColor {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = backgroundColor.cgColor
    }
}

// --- 卡片描边固定在内容之上，不参与鼠标命中和滚动 ---
final class CardOutline: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

class SettingsSurface: TopDownView {
    func text(_ string: String, _ frame: NSRect, size: CGFloat = 13, weight: NSFont.Weight = .medium, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: string)
        field.frame = frame
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        addSubview(field)
        return field
    }

    func styleCard() {
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        let outline = CardOutline(frame: bounds)
        outline.autoresizingMask = [.width, .height]
        outline.wantsLayer = true
        addSubview(outline, positioned: .above, relativeTo: nil)
        needsDisplay = true
        outline.needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }
}

func makeSectionGroupLabel(_ title: String, y: CGFloat, width: CGFloat = SettingsLayout.contentWidth) -> NSTextField {
    let field = NSTextField(labelWithString: title)
    field.frame = NSRect(x: 2, y: y, width: width - 4, height: 18)
    field.font = .systemFont(ofSize: 12, weight: .semibold)
    field.textColor = .secondaryLabelColor
    return field
}

// --- 左侧原生侧边栏控制器：保持背景透明，由 NSSplitViewItem(sidebarWithViewController:) 在 macOS 26 自动呈现浮动液态玻璃 ---
final class SettingsSidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((SettingsSection) -> Void)?

    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private var suppressSelectionCallback = false
    private var pendingSelection: SettingsSection = .general

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: SettingsLayout.sidebarWidth, height: SettingsLayout.windowHeight))

        let brandStack = makeBrandHeader()
        brandStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(brandStack)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("section"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.backgroundColor = .clear
        tableView.rowHeight = 34
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.allowsEmptySelection = false
        tableView.allowsMultipleSelection = false
        tableView.floatsGroupRows = false
        tableView.focusRingType = .default
        tableView.setAccessibilityLabel("设置分类")
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        container.addSubview(scrollView)

        NSLayoutConstraint.activate([
            brandStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            brandStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            brandStack.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 8),

            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: brandStack.bottomAnchor, constant: 12),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])

        view = container
        select(pendingSelection)
    }

    private func makeBrandHeader() -> NSView {
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28)
        ])

        let nameField = NSTextField(labelWithString: "FocusKey")
        nameField.font = .systemFont(ofSize: 13.5, weight: .semibold)
        nameField.textColor = .labelColor

        let versionField = NSTextField(labelWithString: "v\(AppVersion.current)")
        versionField.font = .systemFont(ofSize: 11)
        versionField.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [nameField, versionField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let row = NSStackView(views: [iconView, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        return row
    }

    func select(_ section: SettingsSection) {
        pendingSelection = section
        guard isViewLoaded else { return }
        let row = section.rawValue
        guard tableView.selectedRow != row else {
            refreshCellTints()
            return
        }
        suppressSelectionCallback = true
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionCallback = false
        refreshCellTints()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        SettingsSection.allCases.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let section = SettingsSection(rawValue: row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("SidebarItemCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarItemCell) ?? {
            let created = SidebarItemCell()
            created.identifier = identifier
            return created
        }()
        cell.configure(section: section, selected: tableView.selectedRow == row)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshCellTints()
        guard !suppressSelectionCallback,
              let section = SettingsSection(rawValue: tableView.selectedRow) else { return }
        pendingSelection = section
        onSelect?(section)
    }

    private func refreshCellTints() {
        for row in 0..<SettingsSection.allCases.count {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarItemCell {
                cell.setSelectedVisual(tableView.selectedRow == row)
            }
        }
    }
}

private final class SidebarItemCell: NSTableCellView {
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private var isSelectedRow = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setAccessibilityElement(false)
        addSubview(iconView)

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = .systemFont(ofSize: 13, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        addSubview(titleField)

        imageView = iconView
        textField = titleField

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateTint() }
    }

    func configure(section: SettingsSection, selected: Bool) {
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        iconView.image = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        titleField.stringValue = section.title
        setSelectedVisual(selected)
    }

    func setSelectedVisual(_ selected: Bool) {
        isSelectedRow = selected
        titleField.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .medium)
        updateTint()
    }

    private func updateTint() {
        if backgroundStyle == .emphasized {
            iconView.contentTintColor = .white
        } else {
            iconView.contentTintColor = isSelectedRow ? .controlAccentColor : .secondaryLabelColor
        }
    }
}

// --- 右侧页面外壳控制器：适配 macOS 26 浮动侧边栏安全区，统一标题栏、副标题与内容宿主 ---
final class SettingsDetailViewController: NSViewController {
    private let backgroundView = AdaptiveBackgroundView()
    private let pageChrome = TopDownView()
    private let header = TopDownView()
    private let titleField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private let contentHost = TopDownView()
    private weak var currentAccessory: NSView?
    private weak var currentBody: NSView?

    override func loadView() {
        backgroundView.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailWidth, height: SettingsLayout.windowHeight)
        backgroundView.backgroundColor = .windowBackgroundColor
        backgroundView.wantsLayer = true

        pageChrome.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(pageChrome)

        NSLayoutConstraint.activate([
            pageChrome.leadingAnchor.constraint(equalTo: backgroundView.safeAreaLayoutGuide.leadingAnchor),
            pageChrome.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            pageChrome.topAnchor.constraint(equalTo: backgroundView.topAnchor),
            pageChrome.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor),
            pageChrome.widthAnchor.constraint(equalToConstant: SettingsLayout.detailWidth)
        ])

        header.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailWidth, height: SettingsLayout.headerHeight)
        header.autoresizingMask = [.width]
        pageChrome.addSubview(header)

        titleField.font = .systemFont(ofSize: 18, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.frame = NSRect(x: SettingsLayout.horizontalPadding, y: 20, width: SettingsLayout.contentWidth - 116, height: 24)
        header.addSubview(titleField)

        subtitleField.font = .systemFont(ofSize: 12)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.frame = NSRect(x: SettingsLayout.horizontalPadding, y: 46, width: SettingsLayout.contentWidth - 116, height: 17)
        header.addSubview(subtitleField)

        header.divider(SettingsLayout.headerHeight - 1, inset: SettingsLayout.horizontalPadding, trailingInset: SettingsLayout.horizontalPadding)

        contentHost.frame = NSRect(
            x: 0,
            y: SettingsLayout.headerHeight,
            width: SettingsLayout.detailWidth,
            height: SettingsLayout.windowHeight - SettingsLayout.headerHeight
        )
        contentHost.autoresizingMask = [.width, .height]
        pageChrome.addSubview(contentHost)

        view = backgroundView
    }

    var bodyBounds: NSRect {
        NSRect(
            x: 0,
            y: 0,
            width: SettingsLayout.detailWidth,
            height: SettingsLayout.windowHeight - SettingsLayout.headerHeight
        )
    }

    func display(section: SettingsSection, body: NSView, accessory: NSView? = nil) {
        _ = view
        titleField.stringValue = section.title
        subtitleField.stringValue = section.subtitle
        let textWidth = accessory == nil ? SettingsLayout.contentWidth : SettingsLayout.contentWidth - 116
        titleField.frame.size.width = textWidth
        subtitleField.frame.size.width = textWidth

        if currentAccessory !== accessory {
            currentAccessory?.removeFromSuperview()
            if let accessory {
                accessory.frame.origin = NSPoint(
                    x: SettingsLayout.horizontalPadding + SettingsLayout.contentWidth - accessory.frame.width,
                    y: round((SettingsLayout.headerHeight - accessory.frame.height) / 2) + 4
                )
                header.addSubview(accessory)
            }
            currentAccessory = accessory
        }

        if currentBody !== body {
            currentBody?.removeFromSuperview()
            body.frame = contentHost.bounds
            body.autoresizingMask = [.width, .height]
            contentHost.addSubview(body)
            currentBody = body
        }
    }
}

// --- 标准纵向滚动页面容器，为内容视图提供统一边距与原生 overlay 滚动条 ---
final class SettingsScrollPage: NSScrollView {
    private let canvas = TopDownView()
    private let hostedView: NSView

    init(frame: NSRect, content: NSView, contentHeight: CGFloat) {
        hostedView = content
        super.init(frame: frame)
        drawsBackground = false
        borderType = .noBorder
        scrollerStyle = .overlay
        autohidesScrollers = true
        documentView = canvas
        canvas.addSubview(content)
        updateLayout(contentHeight: contentHeight)
    }

    required init?(coder: NSCoder) { nil }

    func updateLayout(contentHeight: CGFloat) {
        hostedView.frame = NSRect(
            x: SettingsLayout.horizontalPadding,
            y: SettingsLayout.topPadding,
            width: SettingsLayout.contentWidth,
            height: contentHeight
        )
        let totalHeight = max(bounds.height, SettingsLayout.topPadding + contentHeight + SettingsLayout.bottomPadding)
        canvas.frame = NSRect(x: 0, y: 0, width: bounds.width, height: totalHeight)
        hasVerticalScroller = totalHeight > bounds.height + 1
    }
}
