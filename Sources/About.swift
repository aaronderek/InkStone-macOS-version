import AppKit

/// Metadata and license text for a third-party open-source component used by InkStone.
struct OpenSourceLibrary {
    let name: String
    let version: String
    let summary: String
    let licenseName: String
    let copyright: String
    let url: URL
    let licenseText: String
}

/// Application version, copyright credit, and third-party license metadata.
enum AppCredits {
    static let appName = "砚绘 InkStone"
    static let fallbackVersion = "1.1.1"
    static let fallbackCopyright = "© TigerMaxxin 2026"

    private static let spectralFallbackLicense = """
    MIT License

    Copyright (c) 2025 Ronald van Wijnen

    Permission is hereby granted, free of charge, to any person obtaining a
    copy of this software and associated documentation files (the "Software"),
    to deal in the Software without restriction, including without limitation
    the rights to use, copy, modify, merge, publish, distribute, sublicense,
    and/or sell copies of the Software, and to permit persons to whom the
    Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in
    all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
    FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
    DEALINGS IN THE SOFTWARE.
    """

    static func version(bundle: Bundle = .main) -> String {
        if let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return fallbackVersion
    }

    static func copyright(bundle: Bundle = .main) -> String {
        if let raw = bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return fallbackCopyright
    }

    static func openSourceLibraries(bundle: Bundle = .main) -> [OpenSourceLibrary] {
        let licenseText: String
        if let url = bundle.url(forResource: "Spectral-LICENSE", withExtension: "txt"),
           let loaded = try? String(contentsOf: url, encoding: .utf8)
        {
            let trimmed = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
            licenseText = trimmed.isEmpty ? spectralFallbackLicense : trimmed
        } else {
            licenseText = spectralFallbackLicense
        }
        return [
            OpenSourceLibrary(
                name: "Spectral.js",
                version: "3.0.0",
                summary: "光谱颜料混色与 38 波段反射率数据",
                licenseName: "MIT License",
                copyright: "Copyright (c) 2025 Ronald van Wijnen",
                url: URL(string: "https://github.com/rvanwijnen/spectral.js")!,
                licenseText: licenseText
            ),
        ]
    }
}

private final class AboutWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private final class AboutCardView: Plane {
    override init(_ color: NSColor = Theme.card) {
        super.init(color)
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = Theme.cardBorder.cgColor
        }
    }
}

/// Native About window displaying version, copyright credit, and open-source attributions.
final class AboutWindowController: NSWindowController {
    static let shared = AboutWindowController()

    private let titleLabel: NSTextField
    private let versionLabel: NSTextField
    private let copyrightLabel: NSTextField
    private var licenseTextViews: [NSTextView] = []
    private var openSourceURLs: [URL] = []
    private var hasPositioned = false

    var versionText: String { versionLabel.stringValue }
    var copyrightText: String { copyrightLabel.stringValue }
    var licenseText: String { licenseTextViews.map(\.string).joined(separator: "\n\n") }

    init(bundle: Bundle = .main) {
        let width: CGFloat = 420
        let height: CGFloat = 476
        let window = AboutWindow(
            contentRect: CGRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = AppCredits.appName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false

        let root = VisualSurface(
            material: .windowBackground,
            blendingMode: .behindWindow,
            fallbackColor: Theme.ink
        )
        root.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.contentView = root

        let iconView = NSImageView(frame: CGRect(x: 166, y: 28, width: 88, height: 88))
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        root.addSubview(iconView)

        let title = Theme.label(AppCredits.appName, 20, .semibold, color: Theme.text)
        title.alignment = .center
        title.frame = CGRect(x: 24, y: 126, width: 372, height: 26)
        root.addSubview(title)
        titleLabel = title

        let version = Theme.label("版本 \(AppCredits.version(bundle: bundle))", 12, .medium, color: Theme.secondary)
        version.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        version.alignment = .center
        version.frame = CGRect(x: 24, y: 154, width: 372, height: 18)
        root.addSubview(version)
        versionLabel = version

        let copyright = Theme.label(AppCredits.copyright(bundle: bundle), 12, .regular, color: Theme.secondary)
        copyright.alignment = .center
        copyright.frame = CGRect(x: 24, y: 175, width: 372, height: 18)
        root.addSubview(copyright)
        copyrightLabel = copyright

        let divider = Plane(Theme.line)
        divider.frame = CGRect(x: 24, y: 205, width: 372, height: 1)
        root.addSubview(divider)

        let sectionHeader = Theme.label("开源许可", 11.5, .semibold, color: Theme.secondary)
        sectionHeader.frame = CGRect(x: 24, y: 217, width: 372, height: 16)
        root.addSubview(sectionHeader)

        let libraries = AppCredits.openSourceLibraries(bundle: bundle)
        super.init(window: window)

        if let lib = libraries.first {
            let card = AboutCardView(Theme.card)
            card.frame = CGRect(x: 24, y: 239, width: 372, height: 213)
            root.addSubview(card)

            let libTitle = Theme.label("\(lib.name) \(lib.version)", 13, .semibold, color: Theme.text)
            libTitle.frame = CGRect(x: 14, y: 12, width: 220, height: 18)
            card.addSubview(libTitle)

            let linkButton = NSButton(frame: CGRect(x: 268, y: 11, width: 90, height: 20))
            linkButton.isBordered = false
            linkButton.setButtonType(.momentaryChange)
            let linkAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor.linkColor,
            ]
            linkButton.attributedTitle = NSAttributedString(string: "GitHub ↗", attributes: linkAttrs)
            linkButton.alignment = .right
            linkButton.toolTip = lib.url.absoluteString
            linkButton.tag = openSourceURLs.count
            linkButton.target = self
            linkButton.action = #selector(openLibraryURL(_:))
            openSourceURLs.append(lib.url)
            card.addSubview(linkButton)

            let subtitle = Theme.label("\(lib.summary) · \(lib.licenseName)", 11.5, .regular, color: Theme.secondary)
            subtitle.frame = CGRect(x: 14, y: 32, width: 344, height: 16)
            card.addSubview(subtitle)

            let cardDivider = Plane(Theme.line)
            cardDivider.frame = CGRect(x: 14, y: 55, width: 344, height: 1)
            card.addSubview(cardDivider)

            let scrollFrame = CGRect(x: 10, y: 62, width: 352, height: 141)
            let scroll = NSScrollView(frame: scrollFrame)
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay

            let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: scrollFrame.width, height: scrollFrame.height))
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            textView.textColor = Theme.secondary
            textView.textContainerInset = NSSize(width: 4, height: 4)
            textView.minSize = NSSize(width: 0, height: scrollFrame.height)
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.string = lib.licenseText

            scroll.documentView = textView
            card.addSubview(scroll)
            licenseTextViews.append(textView)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func openLibraryURL(_ sender: NSButton) {
        let index = sender.tag
        guard openSourceURLs.indices.contains(index) else { return }
        NSWorkspace.shared.open(openSourceURLs[index])
    }

    func show() {
        guard let window else { return }
        if !hasPositioned {
            if let anchor = NSApp.mainWindow ?? NSApp.keyWindow {
                let anchorFrame = anchor.frame
                let size = window.frame.size
                let origin = CGPoint(
                    x: round(anchorFrame.midX - size.width * 0.5),
                    y: round(anchorFrame.midY - size.height * 0.5)
                )
                window.setFrameOrigin(origin)
            } else {
                window.center()
            }
            hasPositioned = true
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
}
