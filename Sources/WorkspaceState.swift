import AppKit

extension Studio {
    static var defaultEraserPreset: BrushPreset {
        BrushCatalog.factoryPreset(for: .hard)
    }

    func defaultEraserRecipe(for preset: BrushPreset) -> BrushRecipe {
        preset.id == Self.defaultEraserPreset.id ? EraserSettings().recipe : preset.recipe
    }

    func migrateLegacyEraserIfNeeded() {
        guard workspaceState.currentEraserBrush == nil else { return }
        let defaultPreset = Self.defaultEraserPreset
        workspaceState.currentEraserBrush = defaultPreset.id
        if let legacy = workspaceState.eraser {
            let migrated = legacy.recipe
            if migrated != defaultEraserRecipe(for: defaultPreset) {
                var edits = workspaceState.eraserEdits ?? [:]
                edits[defaultPreset.id] = migrated
                workspaceState.eraserEdits = edits
            }
        }
    }

    var selectedPreset: BrushPreset {
        presetStore.preset(id: workspaceState.currentBrush) ?? BrushCatalog.defaultPreset
    }

    var selectedEraserPreset: BrushPreset {
        let id = workspaceState.currentEraserBrush ?? Self.defaultEraserPreset.id
        return presetStore.preset(id: id) ?? Self.defaultEraserPreset
    }

    var activeBrushPreset: BrushPreset {
        tool == .eraser ? selectedEraserPreset : selectedPreset
    }

    var storedBrushRecipe: BrushRecipe {
        workspaceState.edits[workspaceState.currentBrush] ?? selectedPreset.recipe
    }

    var storedEraserRecipe: BrushRecipe {
        let preset = selectedEraserPreset
        return workspaceState.eraserEdits?[preset.id] ?? defaultEraserRecipe(for: preset)
    }

    var currentBrushRecipe: BrushRecipe {
        tool == .brush ? BrushRecipe(settings) : storedBrushRecipe
    }

    var currentEraserRecipe: BrushRecipe {
        tool == .eraser ? BrushRecipe(settings) : storedEraserRecipe
    }

    var activeBrushRecipe: BrushRecipe {
        tool == .eraser ? currentEraserRecipe : currentBrushRecipe
    }

    func stashBrush() {
        stashActiveBrush()
    }

    func stashActiveBrush() {
        if tool == .brush {
            let recipe = BrushRecipe(settings)
            let id = workspaceState.currentBrush
            if recipe != selectedPreset.recipe {
                if workspaceState.edits[id] != recipe { workspaceState.edits[id] = recipe }
            } else if workspaceState.edits[id] != nil {
                workspaceState.edits.removeValue(forKey: id)
            }
        } else if tool == .eraser {
            let recipe = BrushRecipe(settings)
            let preset = selectedEraserPreset
            let base = defaultEraserRecipe(for: preset)
            var edits = workspaceState.eraserEdits ?? [:]
            if recipe != base {
                if edits[preset.id] != recipe {
                    edits[preset.id] = recipe
                    workspaceState.eraserEdits = edits
                }
            } else if edits[preset.id] != nil {
                edits.removeValue(forKey: preset.id)
                workspaceState.eraserEdits = edits
            }
        }
    }

    func selectPreset(_ preset: BrushPreset, focusCanvas: Bool = true) {
        stage.input.endContact()
        if tool == .eraser {
            stashActiveBrush()
            workspaceState.currentEraserBrush = preset.id
            let recipe = workspaceState.eraserEdits?[preset.id] ?? defaultEraserRecipe(for: preset)
            recipe.apply(to: &settings)
            saveSize()
            syncBrushUI()
            if focusCanvas { window?.makeFirstResponder(stage.input) }
            return
        }
        if tool != .brush { use(.brush) }
        stashActiveBrush()
        workspaceState.currentBrush = preset.id
        let recipe = workspaceState.edits[preset.id] ?? preset.recipe
        recipe.apply(to: &settings)
        saveSize()
        syncBrushUI()
        if focusCanvas { window?.makeFirstResponder(stage.input) }
    }

    func resetPreset() {
        if !tool.isBrushStroke { use(.brush) }
        if tool == .eraser {
            let preset = selectedEraserPreset
            defaultEraserRecipe(for: preset).apply(to: &settings)
            workspaceState.eraserEdits?.removeValue(forKey: preset.id)
        } else {
            selectedPreset.recipe.apply(to: &settings)
            workspaceState.edits.removeValue(forKey: selectedPreset.id)
        }
        saveSize()
        syncBrushUI()
    }

    func syncEraserToCurrentBrush() {
        stage.input.endContact()
        if tool == .brush { stashActiveBrush() }
        let brushPreset = selectedPreset
        let brushRecipe = currentBrushRecipe
        workspaceState.currentEraserBrush = brushPreset.id
        var edits = workspaceState.eraserEdits ?? [:]
        let base = defaultEraserRecipe(for: brushPreset)
        edits[brushPreset.id] = brushRecipe == base ? nil : brushRecipe
        workspaceState.eraserEdits = edits
        if tool == .eraser {
            brushRecipe.apply(to: &settings)
            saveSize()
            syncBrushUI()
        } else {
            use(.eraser)
        }
        note("橡皮擦已同步为：\(brushPreset.title)")
    }

    func scheduleWorkspaceSave() {
        guard !suppressWorkspaceSave, window != nil, pendingWorkspaceSave == nil else { return }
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
        } else if tool == .eraser {
            let preset = selectedEraserPreset
            let current = BrushRecipe(settings)
            let base = defaultEraserRecipe(for: preset)
            var edits = snapshot.eraserEdits ?? [:]
            edits[preset.id] = current == base ? nil : current
            snapshot.eraserEdits = edits
            snapshot.currentEraserBrush = preset.id
        }
        snapshot.foreground = paintingColors?.foreground ?? settings.color
        snapshot.background = paintingColors?.background ?? background
        snapshot.transparentSlot = paintingColors?.transparentSlot ?? transparentSlot
        snapshot.swappedFromTransparentBG = paintingColors?.swappedFromTransparentBG ?? swappedFromTransparentBG
        snapshot.eyedropperSampleSource = eyedropperSampleSource
        snapshot.history = recent

        pendingWorkspaceSave?.cancel()
        pendingWorkspaceSave = nil
        if let data = try? JSONEncoder().encode(snapshot) {
            workspaceDefaults.set(data, forKey: WorkspaceState.key)
        }
    }
}
