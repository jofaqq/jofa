import AppKit

/// 面包屑路径栏
final class PathBarView: NSView {
    var onSelect: ((URL) -> Void)?

    private let stack = NSStackView()
    private var components: [URL] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(url: URL) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        // 「最近使用」这类虚拟目录：只显示一个名字
        if let title = VirtualFolder.title(for: url) {
            components = [url]
            let button = NSButton(title: title, target: self, action: #selector(clicked(_:)))
            button.isBordered = false
            button.tag = 0
            button.font = .systemFont(ofSize: 12, weight: .semibold)
            stack.addArrangedSubview(button)
            return
        }

        var chain: [URL] = [URL(fileURLWithPath: "/")]
        var path = "/"
        for part in url.standardizedFileURL.pathComponents where part != "/" {
            path = (path as NSString).appendingPathComponent(part)
            chain.append(URL(fileURLWithPath: path))
        }
        components = chain

        for (index, item) in chain.enumerated() {
            if index > 0 {
                let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
                chevron.contentTintColor = .tertiaryLabelColor
                chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
                stack.addArrangedSubview(chevron)
            }
            let title = item.path == "/" ? FileManager.default.displayName(atPath: "/") : item.lastPathComponent
            let button = NSButton(title: title, target: self, action: #selector(clicked(_:)))
            button.isBordered = false
            button.tag = index
            button.lineBreakMode = .byTruncatingMiddle
            button.font = .systemFont(ofSize: 12, weight: index == chain.count - 1 ? .semibold : .regular)
            button.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(250), for: .horizontal)
            stack.addArrangedSubview(button)
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        guard components.indices.contains(sender.tag) else { return }
        onSelect?(components[sender.tag])
    }
}
