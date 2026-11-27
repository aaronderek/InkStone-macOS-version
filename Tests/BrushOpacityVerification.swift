import AppKit
import Metal

func verifyPressureOpacity(_ gpu: GPU) throws {
    var settings = BrushSettings()
    settings.brush = .hard
    settings.profile.pressureSizeEnabled = false
    settings.profile.pressureFlowEnabled = false
    settings.profile.flow = 0.25
    settings.opacity = 0.5
    let legacyRecipe = BrushRecipe(settings)
    settings.profile.pressureOpacityEnabled = true

    func centerAlphas(_ settings: BrushSettings) -> [Int] {
        let engine = Engine(gpu, width: 64, height: 64)
        engine.replace(.blank(64, 64, paper: false))
        engine.beginStroke(settings, .brush)
        var result: [Int] = []
        // Identical footprints isolate opacity from spacing, size and pressure-dependent flow.
        for (pressure, count): (Float, Int) in [(0.25, 1), (0.25, 96), (1, 96), (0.1, 96)] {
            var sampler = StrokeSampler(settings, .brush)
            let sample = Sample(point: CGPoint(x: 32.5, y: 32.5), pressure: pressure, tilt: .zero, time: 0)
            let dab = sampler.input(sample)[0]
            engine.paint(Array(repeating: dab, count: count))
            gpu.sync()
            var bytes = [UInt8](repeating: 0, count: 4)
            engine.doc.layers[engine.doc.active]?.tiles[TileKey(x: 0, y: 0)]?.getBytes(
                &bytes, bytesPerRow: 4, from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
            result.append(Int(bytes[3]))
        }
        engine.endStroke()
        return result
    }

    let enabled = centerAlphas(settings)
    var constant = settings
    constant.profile.pressureOpacityEnabled = false
    let disabled = centerAlphas(constant)
    guard abs(enabled[0] - 8) <= 1, abs(enabled[1] - 32) <= 1,
          abs(enabled[2] - 128) <= 1, enabled[3] == enabled[2],
          abs(disabled[0] - 32) <= 1, abs(disabled[1] - 128) <= 1, disabled[1] == disabled[3]
    else { throw InkError("笔压覆盖上限或连续落笔流量错误，开启 \(enabled)，关闭 \(disabled)") }

    guard let first = Engine.brushPreviewImage(settings: constant, gpu: gpu, width: 160, height: 32),
          let second = Engine.brushPreviewImage(settings: settings, gpu: gpu, width: 160, height: 32),
          let oldPixels = first.dataProvider?.data, let newPixels = second.dataProvider?.data,
          oldPixels as Data != newPixels as Data
    else { throw InkError("笔触预览未反映压感不透明度") }

    let suite = "inkstone.pressure-opacity-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = BrushPresetStore(defaults: defaults)
    let oldPreset = try store.add(title: "恒定不透明度", recipe: legacyRecipe)
    let enabledPreset = try store.add(title: "压感不透明度", recipe: BrushRecipe(settings))
    let reopened = BrushPresetStore(defaults: defaults)
    guard reopened.preset(id: oldPreset.id)?.recipe == legacyRecipe,
          reopened.preset(id: enabledPreset.id)?.recipe.profile.pressureOpacityEnabled == true,
          BrushRecipe(constant) == legacyRecipe
    else { throw InkError("自定义笔刷和旧版压感设置未正确恢复") }
}
