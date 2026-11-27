import AppKit

final class GradientPanel: Plane {
    static let preferredHeight: CGFloat = 365
    private unowned let studio: Studio
    private let preview = NSImageView()
    private let presetLabel = Theme.label("渐变预设", 11, .semibold)
    private let stopLabel = Theme.label("色标", 11, .semibold)
    private let stopPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let colorWell = NSColorWell()
    private let position = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let addStop = NSButton(image: symbol("plus", 11)!, target: nil, action: nil)
    private let removeStop = NSButton(image: symbol("minus", 11)!, target: nil, action: nil)
    private let map = NSButton(title: "应用渐变映射", target: nil, action: nil)
    private let buttons: [NSButton]
    private var stopIndex = 0

    init(_ studio: Studio) {
        self.studio = studio
        buttons = GradientPreset.allCases.map { NSButton(title: $0.rawValue, target: nil, action: nil) }
        super.init(.clear)
        preview.imageScaling = .scaleAxesIndependently
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 5
        preview.layer?.masksToBounds = true
        for (index, button) in buttons.enumerated() {
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .flexiblePush
            button.imagePosition = .imageAbove
            button.font = .systemFont(ofSize: 10.5, weight: .medium)
            button.tag = index
            button.target = self
            button.action = #selector(choosePreset(_:))
            button.setAccessibilityLabel(GradientPreset.allCases[index].rawValue + "渐变")
            addSubview(button)
        }
        stopPicker.target = self
        stopPicker.action = #selector(selectStop)
        stopPicker.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        stopPicker.setAccessibilityLabel("选择渐变色标")
        if #available(macOS 14.0, *) { colorWell.supportsAlpha = true }
        colorWell.target = self
        colorWell.action = #selector(editColor)
        colorWell.setAccessibilityLabel("色标颜色和透明度")
        position.controlSize = .small
        position.isContinuous = true
        position.target = self
        position.action = #selector(moveStop)
        position.setAccessibilityLabel("色标位置")
        addStop.target = self
        addStop.action = #selector(insertStop)
        addStop.toolTip = "新增色标"
        addStop.setAccessibilityLabel("新增色标")
        removeStop.target = self
        removeStop.action = #selector(deleteStop)
        removeStop.toolTip = "删除色标"
        removeStop.setAccessibilityLabel("删除色标")
        map.bezelStyle = .push
        map.target = self
        map.action = #selector(applyMap)
        map.toolTip = "用当前渐变重新着色活动图层，保留原有透明度"
        for view in [preview, presetLabel, stopLabel, stopPicker, colorWell, position, addStop, removeStop, map] as [NSView] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func sync() {
        let stops = studio.gradientStops
        stopIndex = clamp(stopIndex, 0, stops.count - 1)
        preview.image = studio.colorGradient.image(width: 240, height: 22)
        for (index, button) in buttons.enumerated() {
            let preset = GradientPreset.allCases[index]
            button.state = studio.gradient.preset == preset && studio.gradient.customStops == nil ? .on : .off
            if index < 2 || button.image == nil {
                button.image = ColorGradient(stops: preset.stops(foreground: studio.settings.color, background: studio.background),
                                             reversed: false).image(width: 76, height: 12)
            }
        }
        let names = stops.map { "\(Int(($0.position * 100).rounded()))%" }
        if stopPicker.itemTitles != names {
            stopPicker.removeAllItems()
            stopPicker.addItems(withTitles: names)
        }
        stopPicker.selectItem(at: stopIndex)
        let stop = stops[stopIndex]
        let interior = stopIndex > 0 && stopIndex < stops.count - 1
        position.doubleValue = Double(stop.position)
        position.isEnabled = interior
        removeStop.isEnabled = interior
        addStop.isEnabled = stops.count < 8
        colorWell.color = stop.color.ns.withAlphaComponent(CGFloat(stop.opacity))
    }

    override func layout() {
        super.layout()
        let x: CGFloat = 14
        let w = max(1, bounds.width - x * 2)
        let columnWidth = (w - 8) / 2
        preview.frame = CGRect(x: x, y: 10, width: w, height: 22)
        stopLabel.frame = CGRect(x: x, y: 43, width: w, height: 16)
        stopPicker.frame = CGRect(x: x, y: 64, width: 65, height: 24)
        colorWell.frame = CGRect(x: x + 72, y: 64, width: 50, height: 24)
        addStop.frame = CGRect(x: x + 130, y: 64, width: 28, height: 24)
        removeStop.frame = CGRect(x: x + 162, y: 64, width: 28, height: 24)
        position.frame = CGRect(x: x, y: 95, width: w, height: 18)
        presetLabel.frame = CGRect(x: x, y: 123, width: w, height: 16)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: x + CGFloat(index % 2) * (columnWidth + 8),
                                  y: 143 + CGFloat(index / 2) * 43, width: columnWidth, height: 38)
        }
        map.frame = CGRect(x: x, y: 324, width: w, height: 28)
    }

    @objc private func choosePreset(_ sender: NSButton) {
        studio.gradient.preset = GradientPreset.allCases[sender.tag]
        studio.gradient.customStops = nil
        stopIndex = 0
        sync()
    }

    @objc private func selectStop() {
        stopIndex = stopPicker.indexOfSelectedItem
        sync()
    }

    @objc private func editColor() {
        var stops = studio.gradientStops
        let color = colorWell.color.usingColorSpace(.sRGB) ?? colorWell.color
        stops[stopIndex].color = InkColor(color)
        if #available(macOS 14.0, *) { stops[stopIndex].opacity = Float(color.alphaComponent) }
        studio.gradient.customStops = stops
        sync()
    }

    @objc private func moveStop() {
        var stops = studio.gradientStops
        guard stopIndex > 0 && stopIndex < stops.count - 1 else { return }
        stops[stopIndex].position = clamp(Float(position.doubleValue), stops[stopIndex - 1].position + 0.01,
                                         stops[stopIndex + 1].position - 0.01)
        studio.gradient.customStops = stops
        sync()
    }

    @objc private func insertStop() {
        var stops = studio.gradientStops
        guard stops.count < 8, let left = stops.indices.dropLast().max(by: {
            stops[$0 + 1].position - stops[$0].position < stops[$1 + 1].position - stops[$1].position
        }) else { return }
        let t = (stops[left].position + stops[left + 1].position) * 0.5
        let color = ColorGradient(stops: stops, reversed: false).color(at: t)
        stopIndex = left + 1
        stops.insert(GradientStop(position: t, color: InkColor(color.x, color.y, color.z), opacity: color.w), at: stopIndex)
        studio.gradient.customStops = stops
        sync()
    }

    @objc private func deleteStop() {
        var stops = studio.gradientStops
        guard stopIndex > 0 && stopIndex < stops.count - 1 else { return }
        stops.remove(at: stopIndex)
        stopIndex -= 1
        studio.gradient.customStops = stops
        sync()
    }

    @objc private func applyMap() { studio.applyGradientMap() }
}
