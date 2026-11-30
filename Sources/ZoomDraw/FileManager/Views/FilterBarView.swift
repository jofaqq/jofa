import AppKit

/// 搜索时出现在路径栏下方的筛选条：类型 / 大小 / 修改时间
final class FilterBarView: NSView {
    var onChange: ((SearchFilters) -> Void)?

    private var filters = SearchFilters()
    private let kindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let datePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let title = NSTextField(labelWithString: "筛选：")
        title.font = .systemFont(ofSize: 11)
        title.textColor = .secondaryLabelColor

        for popup in [kindPopup, sizePopup, datePopup] {
            popup.controlSize = .small
            popup.font = .systemFont(ofSize: 11)
            popup.target = self
            popup.action = #selector(changed)
        }
        kindPopup.addItems(withTitles: KindFilter.allCases.map(\.title))
        sizePopup.addItems(withTitles: SizeFilter.allCases.map(\.title))
        datePopup.addItems(withTitles: DateFilter.allCases.map(\.title))

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [title, kindPopup, sizePopup, datePopup, spacer, statusLabel])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reset() {
        filters = SearchFilters()
        kindPopup.selectItem(at: 0)
        sizePopup.selectItem(at: 0)
        datePopup.selectItem(at: 0)
        statusLabel.stringValue = ""
    }

    func setStatus(_ text: String) { statusLabel.stringValue = text }

    @objc private func changed() {
        filters = SearchFilters(
            kind: KindFilter(rawValue: kindPopup.indexOfSelectedItem) ?? .all,
            size: SizeFilter(rawValue: sizePopup.indexOfSelectedItem) ?? .all,
            date: DateFilter(rawValue: datePopup.indexOfSelectedItem) ?? .all
        )
        onChange?(filters)
    }
}
