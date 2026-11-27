import AppKit

extension Studio {
    var eraser: EraserSettings {
        get { workspaceState.eraser ?? EraserSettings() }
        set { workspaceState.eraser = newValue }
    }

    var selectedPreset: BrushPreset {
        presetStore.preset(id: workspaceState.currentBrush) ?? BrushCatalog.defaultPreset
    }

    var currentBrushRecipe: BrushRecipe {
        if tool == .brush { return BrushRecipe(settings) }
        return workspaceState.edits[workspaceState.currentBrush] ?? selectedPreset.recipe
    }

    func stashBrush() {
        guard tool == .brush else { return }
        let recipe = BrushRecipe(settings)
        let id = workspaceState.currentBrush
        if recipe != selectedPreset.recipe {
            if workspaceState.edits[id] != recipe { workspaceState.edits[id] = recipe }
        } else if workspaceState.edits[id] != nil {
            workspaceState.edits.removeValue(forKey: id)
        }
    }

    func selectPreset(_ preset: BrushPreset, focusCanvas: Bool = true) {
        if tool != .brush { use(.brush) }
        stage.input.endContact()
        stashBrush()
        workspaceState.currentBrush = preset.id
        let recipe = workspaceState.edits[preset.id] ?? preset.recipe
        recipe.apply(to: &settings)
        saveSize()
        syncBrushUI()
        if focusCanvas { window?.makeFirstResponder(stage.input) }
    }

    func resetPreset() {
        if tool != .brush { use(.brush) }
        selectedPreset.recipe.apply(to: &settings)
        saveSize()
        syncBrushUI()
    }

    func scheduleWorkspaceSave() {
        guard window != nil, pendingWorkspaceSave == nil else { return }
        let task = DispatchWorkItem { [weak self] in self?.flushWorkspace() }
        pendingWorkspaceSave = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: task)
    }

    func flushWorkspace() {
        guard window != nil else { return }
        var snapshot = workspaceState
        if tool == .brush {
            let current = BrushRecipe(settings)
            snapshot.edits[snapshot.currentBrush] = current == selectedPreset.recipe ? nil : current
        }
        snapshot.foreground = paintingColors?.foreground ?? settings.color
        snapshot.background = paintingColors?.background ?? background
        snapshot.history = recent

        pendingWorkspaceSave?.cancel()
        pendingWorkspaceSave = nil
        if let data = try? JSONEncoder().encode(snapshot) {
            workspaceDefaults.set(data, forKey: WorkspaceState.key)
        }
    }
}
