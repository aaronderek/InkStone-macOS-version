import AppKit
import Foundation

extension Notification.Name {
    static let inkstoneShortcutsDidChange = Notification.Name("studio.inkstone.shortcutsDidChange")
}

enum ShortcutCategory: String, CaseIterable, Codable {
    case tools
    case brushAndColor
    case canvasGestures
    case view
    case layers
    case selection
    case fileAndEdit
    case workspace

    var title: String {
        switch self {
        case .tools: return "工具"
        case .brushAndColor: return "笔刷与颜色"
        case .canvasGestures: return "画布手势"
        case .view: return "视图与画布"
        case .layers: return "图层与蒙版"
        case .selection: return "选区与变换"
        case .fileAndEdit: return "文件与编辑"
        case .workspace: return "窗口与面板"
        }
    }

    var subtitle: String {
        switch self {
        case .tools: return "画笔、橡皮、选区、填充与吸管等单键工具切换"
        case .brushAndColor: return "笔尖大小、硬度、透明色橡皮模式与前后景色操作"
        case .canvasGestures: return "按住修饰键或按键并在画布拖动触发。点击胶囊后按下修饰键松开即可录入纯修饰键手势"
        case .view: return "缩放、旋转、镜像翻转与全屏画布视图控制"
        case .layers: return "图层新建、编组、排序、混合、合并与蒙版操作"
        case .selection: return "选区管理、像素填充清除与自由变换快捷动作"
        case .fileAndEdit: return "撤销重做、搜索、新建、打开、保存与导出"
        case .workspace: return "检查器、笔刷库、笔刷参数与参考图面板显示"
        }
    }

    var icon: String {
        switch self {
        case .tools: return "paintbrush.pointed"
        case .brushAndColor: return "swatchpalette"
        case .canvasGestures: return "hand.draw"
        case .view: return "viewfinder"
        case .layers: return "square.3.layers.3d"
        case .selection: return "lasso"
        case .fileAndEdit: return "doc"
        case .workspace: return "sidebar.trailing"
        }
    }
}

enum ShortcutKind: String, Codable {
    case command
    case tool
    case springTool
    case canvasGesture
}

struct ShortcutModifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt8

    static let control = ShortcutModifiers(rawValue: 1 << 0)
    static let option = ShortcutModifiers(rawValue: 1 << 1)
    static let shift = ShortcutModifiers(rawValue: 1 << 2)
    static let command = ShortcutModifiers(rawValue: 1 << 3)

    init(rawValue: UInt8) {
        self.rawValue = rawValue & 0x0F
    }

    init(nsFlags: NSEvent.ModifierFlags) {
        var bits: UInt8 = 0
        if nsFlags.contains(.control) { bits |= Self.control.rawValue }
        if nsFlags.contains(.option) { bits |= Self.option.rawValue }
        if nsFlags.contains(.shift) { bits |= Self.shift.rawValue }
        if nsFlags.contains(.command) { bits |= Self.command.rawValue }
        rawValue = bits
    }

    var nsFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }

    var count: Int { rawValue.nonzeroBitCount }

    /// Strict Apple HIG modifier glyph order: Control, Option, Shift, Command.
    var displayTokens: [String] {
        var tokens: [String] = []
        if contains(.control) { tokens.append("⌃") }
        if contains(.option) { tokens.append("⌥") }
        if contains(.shift) { tokens.append("⇧") }
        if contains(.command) { tokens.append("⌘") }
        return tokens
    }

    var displayString: String { displayTokens.joined() }

    var accessibilityDescription: String {
        var names: [String] = []
        if contains(.control) { names.append("Control") }
        if contains(.option) { names.append("Option") }
        if contains(.shift) { names.append("Shift") }
        if contains(.command) { names.append("Command") }
        return names.joined(separator: "+")
    }
}

/// Hardware-independent ANSI macOS virtual key code lookup with CJK IME punctuation normalization.
enum KeyCodeMap {
    // Letters
    static let a: UInt16 = 0
    static let s: UInt16 = 1
    static let d: UInt16 = 2
    static let f: UInt16 = 3
    static let h: UInt16 = 4
    static let g: UInt16 = 5
    static let z: UInt16 = 6
    static let x: UInt16 = 7
    static let c: UInt16 = 8
    static let v: UInt16 = 9
    static let b: UInt16 = 11
    static let q: UInt16 = 12
    static let w: UInt16 = 13
    static let e: UInt16 = 14
    static let r: UInt16 = 15
    static let y: UInt16 = 16
    static let t: UInt16 = 17
    static let o: UInt16 = 31
    static let u: UInt16 = 32
    static let i: UInt16 = 34
    static let p: UInt16 = 35
    static let l: UInt16 = 37
    static let j: UInt16 = 38
    static let k: UInt16 = 40
    static let n: UInt16 = 45
    static let m: UInt16 = 46

    // Digits
    static let digit1: UInt16 = 18
    static let digit2: UInt16 = 19
    static let digit3: UInt16 = 20
    static let digit4: UInt16 = 21
    static let digit6: UInt16 = 22
    static let digit5: UInt16 = 23
    static let equal: UInt16 = 24
    static let digit9: UInt16 = 25
    static let digit7: UInt16 = 26
    static let minus: UInt16 = 27
    static let digit8: UInt16 = 28
    static let digit0: UInt16 = 29

    // Punctuation
    static let rightBracket: UInt16 = 30
    static let leftBracket: UInt16 = 33
    static let quote: UInt16 = 39
    static let semicolon: UInt16 = 41
    static let backslash: UInt16 = 42
    static let comma: UInt16 = 43
    static let slash: UInt16 = 44
    static let period: UInt16 = 47
    static let grave: UInt16 = 50

    // Control & navigation
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let keypadEnter: UInt16 = 76
    static let home: UInt16 = 115
    static let pageUp: UInt16 = 116
    static let forwardDelete: UInt16 = 117
    static let end: UInt16 = 119
    static let pageDown: UInt16 = 121
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    static let downArrow: UInt16 = 125
    static let upArrow: UInt16 = 126

    // Function keys
    static let functionKeys: [UInt16: (label: String, scalar: Int)] = [
        122: ("F1", NSF1FunctionKey), 120: ("F2", NSF2FunctionKey), 99: ("F3", NSF3FunctionKey),
        118: ("F4", NSF4FunctionKey), 96: ("F5", NSF5FunctionKey), 97: ("F6", NSF6FunctionKey),
        98: ("F7", NSF7FunctionKey), 100: ("F8", NSF8FunctionKey), 101: ("F9", NSF9FunctionKey),
        109: ("F10", NSF10FunctionKey), 103: ("F11", NSF11FunctionKey), 111: ("F12", NSF12FunctionKey),
        105: ("F13", NSF13FunctionKey), 107: ("F14", NSF14FunctionKey), 113: ("F15", NSF15FunctionKey),
        106: ("F16", NSF16FunctionKey), 64: ("F17", NSF17FunctionKey), 79: ("F18", NSF18FunctionKey),
        80: ("F19", NSF19FunctionKey), 90: ("F20", NSF20FunctionKey),
    ]

    private static let entries: [UInt16: (display: String, menu: String)] = [
        a: ("A", "a"), s: ("S", "s"), d: ("D", "d"), f: ("F", "f"), h: ("H", "h"), g: ("G", "g"),
        z: ("Z", "z"), x: ("X", "x"), c: ("C", "c"), v: ("V", "v"), b: ("B", "b"), q: ("Q", "q"),
        w: ("W", "w"), e: ("E", "e"), r: ("R", "r"), y: ("Y", "y"), t: ("T", "t"), o: ("O", "o"),
        u: ("U", "u"), i: ("I", "i"), p: ("P", "p"), l: ("L", "l"), j: ("J", "j"), k: ("K", "k"),
        n: ("N", "n"), m: ("M", "m"),
        digit0: ("0", "0"), digit1: ("1", "1"), digit2: ("2", "2"), digit3: ("3", "3"), digit4: ("4", "4"),
        digit5: ("5", "5"), digit6: ("6", "6"), digit7: ("7", "7"), digit8: ("8", "8"), digit9: ("9", "9"),
        equal: ("=", "="), minus: ("-", "-"),
        leftBracket: ("[", "["), rightBracket: ("]", "]"),
        quote: ("'", "'"), semicolon: (";", ";"), backslash: ("\\", "\\"),
        comma: (",", ","), slash: ("/", "/"), period: (".", "."), grave: ("`", "`"),
        returnKey: ("↩", "\r"), keypadEnter: ("⌤", "\r"),
        tab: ("⇥", "\t"), space: ("空格", " "),
        delete: ("⌫", "\u{08}"),
        forwardDelete: ("⌦", String(UnicodeScalar(NSDeleteFunctionKey)!)),
        escape: ("⎋", "\u{1b}"),
        home: ("↖", String(UnicodeScalar(NSHomeFunctionKey)!)),
        end: ("↘", String(UnicodeScalar(NSEndFunctionKey)!)),
        pageUp: ("⇞", String(UnicodeScalar(NSPageUpFunctionKey)!)),
        pageDown: ("⇟", String(UnicodeScalar(NSPageDownFunctionKey)!)),
        leftArrow: ("←", String(UnicodeScalar(NSLeftArrowFunctionKey)!)),
        rightArrow: ("→", String(UnicodeScalar(NSRightArrowFunctionKey)!)),
        downArrow: ("↓", String(UnicodeScalar(NSDownArrowFunctionKey)!)),
        upArrow: ("↑", String(UnicodeScalar(NSUpArrowFunctionKey)!)),
        // Keypad
        82: ("Num0", "0"), 83: ("Num1", "1"), 84: ("Num2", "2"), 85: ("Num3", "3"), 86: ("Num4", "4"),
        87: ("Num5", "5"), 88: ("Num6", "6"), 89: ("Num7", "7"), 91: ("Num8", "8"), 92: ("Num9", "9"),
        65: ("Num.", "."), 67: ("Num*", "*"), 69: ("Num+", "+"), 75: ("Num/", "/"), 78: ("Num-", "-"), 81: ("Num=", "="),
    ]

    /// Fallback map for CJK full-width characters or synthetic events whose keyCode isn't populated.
    private static let characterFallback: [String: UInt16] = [
        "[": leftBracket, "【": leftBracket, "［": leftBracket, "{": leftBracket, "「": leftBracket,
        "]": rightBracket, "】": rightBracket, "］": rightBracket, "}": rightBracket, "」": rightBracket,
        "\\": backslash, "、": backslash, "|": backslash,
        ",": comma, "，": comma, "<": comma,
        ".": period, "。": period, ">": period,
        "/": slash, "／": slash, "?": slash, "？": slash,
        ";": semicolon, "；": semicolon, ":": semicolon, "：": semicolon,
        "'": quote, "‘": quote, "’": quote, "\"": quote, "“": quote, "”": quote,
        "-": minus, "_": minus, "—": minus,
        "=": equal, "+": equal,
        "`": grave, "~": grave, "·": grave,
        " ": space, "\u{00A0}": space,
        "a": a, "s": s, "d": d, "f": f, "h": h, "g": g, "z": z, "x": x, "c": c, "v": v,
        "b": b, "q": q, "w": w, "e": e, "r": r, "y": y, "t": t, "o": o, "u": u, "i": i,
        "p": p, "l": l, "j": j, "k": k, "n": n, "m": m,
        "0": digit0, "1": digit1, "2": digit2, "3": digit3, "4": digit4,
        "5": digit5, "6": digit6, "7": digit7, "8": digit8, "9": digit9,
    ]

    static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        functionKeys[keyCode] != nil
    }

    static func isArrowKey(_ keyCode: UInt16) -> Bool {
        keyCode == leftArrow || keyCode == rightArrow || keyCode == upArrow || keyCode == downArrow
    }

    static func isSupportedKeyCode(_ keyCode: UInt16) -> Bool {
        entries[keyCode] != nil || functionKeys[keyCode] != nil
    }

    static func displayName(for keyCode: UInt16, fallback: String? = nil) -> String {
        if let fn = functionKeys[keyCode] { return fn.label }
        if let entry = entries[keyCode] { return entry.display }
        if let fallback, !fallback.isEmpty { return fallback.uppercased() }
        return "#\(keyCode)"
    }

    static func menuKeyEquivalent(for keyCode: UInt16, fallback: String? = nil) -> String {
        if let fn = functionKeys[keyCode], let scalar = UnicodeScalar(fn.scalar) {
            return String(scalar)
        }
        if let entry = entries[keyCode] { return entry.menu }
        return fallback?.lowercased() ?? ""
    }

    static func resolvedKeyCode(from event: NSEvent) -> UInt16? {
        if isSupportedKeyCode(event.keyCode) {
            // Synthetic tests occasionally pass keyCode 0 (ANSI 'a') with a different character.
            if event.keyCode == a,
               let raw = event.charactersIgnoringModifiers?.lowercased(),
               !raw.isEmpty, raw != "a",
               let mapped = characterFallback[raw]
            {
                return mapped
            }
            return event.keyCode
        }
        if let raw = event.charactersIgnoringModifiers?.lowercased(), let mapped = characterFallback[raw] {
            return mapped
        }
        if let raw = event.characters?.lowercased(), let mapped = characterFallback[raw] {
            return mapped
        }
        return nil
    }

    static func digitValue(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case digit0: return 0
        case digit1: return 1
        case digit2: return 2
        case digit3: return 3
        case digit4: return 4
        case digit5: return 5
        case digit6: return 6
        case digit7: return 7
        case digit8: return 8
        case digit9: return 9
        default: return nil
        }
    }
}

struct KeyStroke: Codable, Hashable {
    var keyCode: UInt16
    var modifiers: ShortcutModifiers
    var keyEquivalent: String

    init(keyCode: UInt16, modifiers: ShortcutModifiers = [], keyEquivalent: String? = nil) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyEquivalent = keyEquivalent ?? KeyCodeMap.menuKeyEquivalent(for: keyCode)
    }

    /// Only shortcuts with Command/Control (or function keys) attach directly to NSMenuItem.keyEquivalent
    /// so bare letters and symbols never hijack typing inside text fields.
    var isMenuAccelerator: Bool {
        !modifiers.intersection([.command, .control]).isEmpty || KeyCodeMap.isFunctionKey(keyCode)
    }

    var keyDisplayName: String {
        KeyCodeMap.displayName(for: keyCode, fallback: keyEquivalent)
    }

    var displayTokens: [String] {
        modifiers.displayTokens + [keyDisplayName]
    }

    var displayString: String {
        modifiers.displayString + keyDisplayName
    }

    var accessibilityDescription: String {
        let modDesc = modifiers.accessibilityDescription
        return modDesc.isEmpty ? keyDisplayName : "\(modDesc)+\(keyDisplayName)"
    }

    func matches(_ event: NSEvent) -> Bool {
        guard let code = KeyCodeMap.resolvedKeyCode(from: event) else { return false }
        let eventMods = ShortcutModifiers(nsFlags: event.modifierFlags)
        guard eventMods == modifiers else { return false }
        if code == keyCode { return true }
        // Forward Delete (⌦) acts as Delete (⌫) when the binding targets Backspace.
        if keyCode == KeyCodeMap.delete && code == KeyCodeMap.forwardDelete { return true }
        return false
    }
}

struct CanvasGestureTrigger: Codable, Hashable {
    var keyCode: UInt16?
    var modifiers: ShortcutModifiers

    init(keyCode: UInt16? = nil, modifiers: ShortcutModifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    var isValid: Bool { keyCode != nil || !modifiers.isEmpty }

    /// Specificity ranking ensures more specific chords win cleanly (e.g. ⌥+Space 110 > Space 100 > ⌃⌥ 20 > ⌥ 10).
    var specificity: Int { (keyCode != nil ? 100 : 0) + modifiers.count * 10 }

    func displayString(verb: String = "拖动") -> String {
        var parts: [String] = []
        if !modifiers.isEmpty { parts.append(modifiers.displayString) }
        if let keyCode { parts.append(KeyCodeMap.displayName(for: keyCode)) }
        parts.append(verb)
        return parts.joined(separator: " + ")
    }

    var displayString: String { displayString(verb: "拖动") }

    var compactTriggerString: String {
        var parts: [String] = []
        if !modifiers.isEmpty { parts.append(modifiers.displayString) }
        if let keyCode { parts.append(KeyCodeMap.displayName(for: keyCode)) }
        return parts.joined(separator: " + ")
    }

    func accessibilityDescription(verb: String = "拖动") -> String {
        var parts: [String] = []
        let modDesc = modifiers.accessibilityDescription
        if !modDesc.isEmpty { parts.append(modDesc) }
        if let keyCode { parts.append(KeyCodeMap.displayName(for: keyCode)) }
        parts.append(verb)
        return parts.joined(separator: "+")
    }

    func matches(heldKeyCodes: Set<UInt16>, modifiers current: ShortcutModifiers) -> Bool {
        guard isValid else { return false }
        if let keyCode {
            return heldKeyCodes.contains(keyCode) && modifiers.isSubset(of: current)
        }
        // Modifier-only gestures require exact modifiers so ⌃⌥ or ⇧⌥ never misfires ⌥ eyedropper.
        return current == modifiers
    }
}

enum ShortcutBinding: Codable, Hashable {
    case key(KeyStroke)
    case gesture(CanvasGestureTrigger)

    var keyStroke: KeyStroke? {
        if case .key(let ks) = self { return ks }
        return nil
    }

    var gestureTrigger: CanvasGestureTrigger? {
        if case .gesture(let gt) = self { return gt }
        return nil
    }

    func displayString(for action: ShortcutAction? = nil) -> String {
        switch self {
        case .key(let ks): return ks.displayString
        case .gesture(let gt): return gt.displayString(verb: action?.gestureVerb ?? "拖动")
        }
    }

    func accessibilityDescription(for action: ShortcutAction? = nil) -> String {
        switch self {
        case .key(let ks): return ks.accessibilityDescription
        case .gesture(let gt): return gt.accessibilityDescription(verb: action?.gestureVerb ?? "拖动")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, key, gesture
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "key":
            self = .key(try c.decode(KeyStroke.self, forKey: .key))
        case "gesture":
            self = .gesture(try c.decode(CanvasGestureTrigger.self, forKey: .gesture))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown shortcut binding type \(type)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .key(let ks):
            try c.encode("key", forKey: .type)
            try c.encode(ks, forKey: .key)
        case .gesture(let gt):
            try c.encode("gesture", forKey: .type)
            try c.encode(gt, forKey: .gesture)
        }
    }
}

enum BindingOverride: Codable, Hashable {
    case bound(ShortcutBinding)
    case unbound

    private enum CodingKeys: String, CodingKey {
        case state, binding
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let state = try c.decode(String.self, forKey: .state)
        switch state {
        case "unbound":
            self = .unbound
        case "bound":
            self = .bound(try c.decode(ShortcutBinding.self, forKey: .binding))
        default:
            throw DecodingError.dataCorruptedError(forKey: .state, in: c, debugDescription: "Unknown override state \(state)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unbound:
            try c.encode("unbound", forKey: .state)
        case .bound(let b):
            try c.encode("bound", forKey: .state)
            try c.encode(b, forKey: .binding)
        }
    }
}

enum ShortcutAction: String, CaseIterable, Codable {
    // MARK: Tools (17)
    case toolBrush
    case toolSmudge
    case toolEraser
    case toolWillow
    case toolWillowMode
    case toolBucket
    case toolGradient
    case toolCycleFill
    case toolPicker
    case eyedropperToggleSampleSource
    case toolLasso
    case toolWand
    case toolMove
    case toolLiquify
    case toolTransform
    case toolHand
    case toolZoom

    // MARK: Brush & Color (14)
    case brushSizeDecrease
    case brushSizeIncrease
    case brushHardnessDecrease
    case brushHardnessIncrease
    case colorToggleTransparent
    case colorToggleBackgroundTransparent
    case colorSwap
    case colorResetDefault
    case eraserSyncToCurrentBrush
    case brushTogglePigment
    case brushTogglePressureSize
    case brushTogglePressureOpacity
    case brushTogglePressureFlow
    case smudgeToggleAxisLock

    // MARK: Canvas Gestures (5)
    case gesturePan
    case gestureRotate
    case gestureRotateAlt
    case gestureResizeBrush
    case gestureEyedropper

    // MARK: View & Canvas (10)
    case viewFit
    case viewActualPixels
    case viewZoomIn
    case viewZoomOut
    case viewFlipHorizontal
    case viewFlipVertical
    case viewRotateLeft
    case viewRotateRight
    case viewResetOrientation
    case viewToggleFullScreen

    // MARK: Layers & Masks (17)
    case layerNew
    case layerNewGroup
    case layerGroupActive
    case layerToggleVisible
    case layerDuplicate
    case layerRename
    case layerMoveUp
    case layerMoveDown
    case layerToggleClipping
    case layerToggleAlphaLock
    case layerLoadAlpha
    case layerMergeDown
    case layerMergeGroup
    case layerMergeVisible
    case layerDelete
    case layerMaskToggleSolo
    case layerMaskToggleEnabled

    // MARK: Selection & Transform (9)
    case selectionDeselect
    case selectionInvert
    case selectionRefine
    case editFillForeground
    case editFillBackground
    case editClearPixels
    case transformFlipH
    case transformFlipV
    case transformRotate90

    // MARK: File & Edit (11)
    case editUndo
    case editRedo
    case editSearch
    case fileNew
    case fileOpen
    case filePlaceImage
    case fileCanvasProperties
    case fileReturnGallery
    case fileSave
    case fileSaveAs
    case fileExport

    // MARK: Workspace & Panels (5)
    case panelToggleInspector
    case panelBrushLibrary
    case panelBrushParams
    case panelReference
    case panelGradientMap

    var category: ShortcutCategory {
        switch self {
        case .toolBrush, .toolSmudge, .toolEraser, .toolWillow, .toolWillowMode,
             .toolBucket, .toolGradient, .toolCycleFill, .toolPicker, .eyedropperToggleSampleSource,
             .toolLasso, .toolWand, .toolMove, .toolLiquify, .toolTransform, .toolHand, .toolZoom:
            return .tools
        case .brushSizeDecrease, .brushSizeIncrease, .brushHardnessDecrease, .brushHardnessIncrease,
             .colorToggleTransparent, .colorToggleBackgroundTransparent, .colorSwap, .colorResetDefault,
             .eraserSyncToCurrentBrush, .brushTogglePigment, .brushTogglePressureSize,
             .brushTogglePressureOpacity, .brushTogglePressureFlow, .smudgeToggleAxisLock:
            return .brushAndColor
        case .gesturePan, .gestureRotate, .gestureRotateAlt, .gestureResizeBrush, .gestureEyedropper:
            return .canvasGestures
        case .viewFit, .viewActualPixels, .viewZoomIn, .viewZoomOut, .viewFlipHorizontal,
             .viewFlipVertical, .viewRotateLeft, .viewRotateRight, .viewResetOrientation, .viewToggleFullScreen:
            return .view
        case .layerNew, .layerNewGroup, .layerGroupActive, .layerToggleVisible, .layerDuplicate,
             .layerRename, .layerMoveUp, .layerMoveDown, .layerToggleClipping, .layerToggleAlphaLock,
             .layerLoadAlpha, .layerMergeDown, .layerMergeGroup, .layerMergeVisible, .layerDelete,
             .layerMaskToggleSolo, .layerMaskToggleEnabled:
            return .layers
        case .selectionDeselect, .selectionInvert, .selectionRefine, .editFillForeground,
             .editFillBackground, .editClearPixels, .transformFlipH, .transformFlipV, .transformRotate90:
            return .selection
        case .editUndo, .editRedo, .editSearch, .fileNew, .fileOpen, .filePlaceImage,
             .fileCanvasProperties, .fileReturnGallery, .fileSave, .fileSaveAs, .fileExport:
            return .fileAndEdit
        case .panelToggleInspector, .panelBrushLibrary, .panelBrushParams, .panelReference, .panelGradientMap:
            return .workspace
        }
    }

    var kind: ShortcutKind {
        switch self {
        case .toolBrush, .toolSmudge, .toolEraser, .toolWillow, .toolBucket, .toolGradient,
             .toolPicker, .toolLasso, .toolWand, .toolMove, .toolLiquify, .toolTransform, .toolHand:
            return .tool
        case .toolZoom:
            return .springTool
        case .gesturePan, .gestureRotate, .gestureRotateAlt, .gestureResizeBrush, .gestureEyedropper:
            return .canvasGesture
        default:
            return .command
        }
    }

    var gestureVerb: String {
        self == .gestureEyedropper ? "点击/拖动" : "拖动"
    }

    var title: String {
        switch self {
        case .toolBrush: return "画笔"
        case .toolSmudge: return "涂抹"
        case .toolEraser: return "橡皮擦"
        case .toolWillow: return "柳叶笔"
        case .toolWillowMode: return "切换柳叶铺色与擦除"
        case .toolBucket: return "油漆桶"
        case .toolGradient: return "渐变"
        case .toolCycleFill: return "切换油漆桶与渐变"
        case .toolPicker: return "吸管"
        case .eyedropperToggleSampleSource: return "切换吸管取样范围"
        case .toolLasso: return "套索"
        case .toolWand: return "魔棒"
        case .toolMove: return "移动"
        case .toolLiquify: return "液化"
        case .toolTransform: return "自由变换"
        case .toolHand: return "抓手"
        case .toolZoom: return "缩放"

        case .brushSizeDecrease: return "减小笔尖大小"
        case .brushSizeIncrease: return "增大笔尖大小"
        case .brushHardnessDecrease: return "降低笔刷硬度"
        case .brushHardnessIncrease: return "提高笔刷硬度"
        case .colorToggleTransparent: return "透明色（画笔橡皮模式）"
        case .colorToggleBackgroundTransparent: return "将背景色设为透明"
        case .colorSwap: return "交换前景与背景色"
        case .colorResetDefault: return "恢复默认黑白色"
        case .eraserSyncToCurrentBrush: return "橡皮同步当前画笔"
        case .brushTogglePigment: return "切换颜料混色"
        case .brushTogglePressureSize: return "切换笔压控制大小"
        case .brushTogglePressureOpacity: return "切换笔压控制不透明度"
        case .brushTogglePressureFlow: return "切换笔压控制流量"
        case .smudgeToggleAxisLock: return "切换涂抹双轴锁定"

        case .gesturePan: return "临时抓手平移画布"
        case .gestureRotate: return "临时旋转画布"
        case .gestureRotateAlt: return "临时旋转画布（备用）"
        case .gestureResizeBrush: return "拖动调整笔尖大小"
        case .gestureEyedropper: return "临时吸管取色"

        case .viewFit: return "适合窗口"
        case .viewActualPixels: return "实际像素 (100%)"
        case .viewZoomIn: return "放大画布"
        case .viewZoomOut: return "缩小画布"
        case .viewFlipHorizontal: return "水平翻转视图"
        case .viewFlipVertical: return "垂直翻转视图"
        case .viewRotateLeft: return "向左旋转 15°"
        case .viewRotateRight: return "向右旋转 15°"
        case .viewResetOrientation: return "重置旋转与翻转"
        case .viewToggleFullScreen: return "进入或退出全屏"

        case .layerNew: return "新建图层"
        case .layerNewGroup: return "新建空组"
        case .layerGroupActive: return "从当前图层建立组"
        case .layerToggleVisible: return "显示或隐藏当前图层"
        case .layerDuplicate: return "复制图层"
        case .layerRename: return "重命名图层…"
        case .layerMoveUp: return "上移一层"
        case .layerMoveDown: return "下移一层"
        case .layerToggleClipping: return "创建或释放剪切蒙版"
        case .layerToggleAlphaLock: return "锁定透明像素"
        case .layerLoadAlpha: return "载入图层像素"
        case .layerMergeDown: return "向下合并"
        case .layerMergeGroup: return "合并当前组"
        case .layerMergeVisible: return "合并可见图层"
        case .layerDelete: return "删除图层"
        case .layerMaskToggleSolo: return "单独查看蒙版"
        case .layerMaskToggleEnabled: return "启用或停用蒙版"

        case .selectionDeselect: return "取消选择"
        case .selectionInvert: return "反向选区"
        case .selectionRefine: return "羽化/扩展选区…"
        case .editFillForeground: return "用前景色填充"
        case .editFillBackground: return "用背景色填充"
        case .editClearPixels: return "清除选中像素"
        case .transformFlipH: return "变换水平翻转"
        case .transformFlipV: return "变换垂直翻转"
        case .transformRotate90: return "变换顺时针旋转 90°"

        case .editUndo: return "撤销"
        case .editRedo: return "重做"
        case .editSearch: return "搜索…"
        case .fileNew: return "新建画布…"
        case .fileOpen: return "打开或导入 PSD/图片…"
        case .filePlaceImage: return "添加图片为图层…"
        case .fileCanvasProperties: return "画布属性…"
        case .fileReturnGallery: return "返回作品库"
        case .fileSave: return "保存画稿"
        case .fileSaveAs: return "另存为…"
        case .fileExport: return "导出 PNG / JPEG…"

        case .panelToggleInspector: return "显示或隐藏检查器"
        case .panelBrushLibrary: return "打开笔刷库"
        case .panelBrushParams: return "显示笔刷参数"
        case .panelReference: return "显示或隐藏参考图"
        case .panelGradientMap: return "渐变映射…"
        }
    }

    var subtitle: String? {
        switch self {
        case .toolZoom: return "轻按切换缩放工具，按住拖动临时平滑缩放"
        case .eyedropperToggleSampleSource: return "在「当前图层」与「所有可见图层」取样之间切换"
        case .colorToggleTransparent: return "保持当前笔刷材质，一键切换透明擦除模式"
        case .colorToggleBackgroundTransparent: return "设为透明后配合交换前背景色即可当橡皮使用"
        case .eraserSyncToCurrentBrush: return "将橡皮擦笔刷同步为当前画笔预设"
        case .gestureResizeBrush: return "左右拖动调节笔尖直径，可选上下拖动调节硬度"
        case .gestureRotateAlt: return "备用画布旋转手势；如将 ⌥+空格 分配给调笔尖可自动解绑"
        case .gestureEyedropper: return "在画笔、橡皮、涂抹或柳叶笔下按住临时取色"
        default: return nil
        }
    }

    var icon: String {
        switch self {
        case .toolBrush: return "paintbrush.pointed"
        case .toolSmudge: return "hand.draw"
        case .toolEraser: return "eraser"
        case .toolWillow, .toolWillowMode: return "leaf"
        case .toolBucket, .toolCycleFill: return "drop.fill"
        case .toolGradient, .panelGradientMap: return "square.lefthalf.filled"
        case .toolPicker, .eyedropperToggleSampleSource, .gestureEyedropper: return "eyedropper"
        case .toolLasso: return "lasso"
        case .toolWand: return "wand.and.stars"
        case .toolMove: return "arrow.up.and.down.and.arrow.left.and.right"
        case .toolLiquify: return "tornado"
        case .toolTransform, .transformFlipH, .transformFlipV, .transformRotate90: return "crop.rotate"
        case .toolHand, .gesturePan: return "hand.raised"
        case .toolZoom, .viewZoomIn, .viewZoomOut: return "magnifyingglass"

        case .brushSizeDecrease, .brushSizeIncrease, .gestureResizeBrush: return "circle.dashed"
        case .brushHardnessDecrease, .brushHardnessIncrease: return "circle.lefthalf.filled"
        case .colorToggleTransparent, .colorToggleBackgroundTransparent: return "checkerboard.rectangle"
        case .colorSwap: return "arrow.left.arrow.right"
        case .colorResetDefault: return "circle.righthalf.filled"
        case .eraserSyncToCurrentBrush: return "arrow.triangle.2.circlepath"
        case .brushTogglePigment: return "drop"
        case .brushTogglePressureSize: return "scribble.variable"
        case .brushTogglePressureOpacity: return "circle.lefthalf.striped.horizontal"
        case .brushTogglePressureFlow: return "drop.halffull"
        case .smudgeToggleAxisLock: return "lock"

        case .gestureRotate, .gestureRotateAlt, .viewRotateLeft, .viewRotateRight: return "rotate.right"
        case .viewFit: return "arrow.down.right.and.arrow.up.left"
        case .viewActualPixels: return "viewfinder"
        case .viewFlipHorizontal: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .viewFlipVertical: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        case .viewResetOrientation: return "arrow.counterclockwise"
        case .viewToggleFullScreen: return "arrow.up.left.and.arrow.down.right"

        case .layerNew: return "plus.square"
        case .layerNewGroup, .layerGroupActive: return "folder.badge.plus"
        case .layerToggleVisible: return "eye"
        case .layerDuplicate: return "square.on.square"
        case .layerRename: return "pencil"
        case .layerMoveUp: return "arrow.up.square"
        case .layerMoveDown: return "arrow.down.square"
        case .layerToggleClipping: return "arrow.turn.down.right"
        case .layerToggleAlphaLock: return "lock.fill"
        case .layerLoadAlpha: return "selection.pin.in.out"
        case .layerMergeDown, .layerMergeGroup, .layerMergeVisible: return "square.stack.3d.down.right"
        case .layerDelete, .editClearPixels: return "trash"
        case .layerMaskToggleSolo, .layerMaskToggleEnabled: return "rectangle.inset.filled"

        case .selectionDeselect: return "xmark.circle"
        case .selectionInvert: return "arrow.triangle.2.circlepath"
        case .selectionRefine: return "sparkles"
        case .editFillForeground, .editFillBackground: return "paintbrush.fill"

        case .editUndo: return "arrow.uturn.backward"
        case .editRedo: return "arrow.uturn.forward"
        case .editSearch: return "magnifyingglass"
        case .fileNew: return "doc.badge.plus"
        case .fileOpen: return "folder"
        case .filePlaceImage: return "photo.badge.plus"
        case .fileCanvasProperties: return "aspectratio"
        case .fileReturnGallery: return "square.grid.2x2"
        case .fileSave, .fileSaveAs: return "square.and.arrow.down"
        case .fileExport: return "square.and.arrow.up"

        case .panelToggleInspector: return "sidebar.trailing"
        case .panelBrushLibrary: return "books.vertical"
        case .panelBrushParams: return "slider.horizontal.3"
        case .panelReference: return "photo"
        }
    }

    var searchAliases: String {
        switch self {
        case .toolBrush: return "brush pen paint huabi"
        case .toolSmudge: return "smudge blend blur tumo"
        case .toolEraser: return "eraser xiangpi"
        case .toolWillow: return "willow lasso fill liuye"
        case .toolWillowMode: return "willow erase fill mode"
        case .toolBucket: return "bucket paint fill youqitong"
        case .toolGradient: return "gradient jianbian"
        case .toolCycleFill: return "bucket gradient toggle fill"
        case .toolPicker: return "eyedropper color picker sample xiguan"
        case .eyedropperToggleSampleSource: return "eyedropper current layer all layers sample source xiguan quse"
        case .toolLasso: return "lasso select taosuo"
        case .toolWand: return "magic wand select mobang"
        case .toolMove: return "move yidong"
        case .toolLiquify: return "liquify warp yehua"
        case .toolTransform: return "free transform scale rotate bianhuan"
        case .toolHand: return "hand pan zhuashou"
        case .toolZoom: return "zoom magnify suofang"
        case .brushSizeDecrease: return "brush size smaller decrease bijian daxiao"
        case .brushSizeIncrease: return "brush size larger increase bijian daxiao"
        case .brushHardnessDecrease: return "brush hardness softer decrease yingdu"
        case .brushHardnessIncrease: return "brush hardness harder increase yingdu"
        case .colorToggleTransparent: return "transparent color eraser csp toumingse xiangpi"
        case .colorToggleBackgroundTransparent: return "background transparent color beijing toumingse"
        case .colorSwap: return "swap foreground background color jiaohuan"
        case .colorResetDefault: return "default black white color heibai"
        case .eraserSyncToCurrentBrush: return "eraser sync brush preset tongbu"
        case .brushTogglePigment: return "pigment spectral mix yanliao"
        case .brushTogglePressureSize: return "pressure size biya"
        case .brushTogglePressureOpacity: return "pressure opacity biya"
        case .brushTogglePressureFlow: return "pressure flow biya"
        case .smudgeToggleAxisLock: return "smudge axis lock"
        case .gesturePan: return "pan hand space drag pingyi"
        case .gestureRotate: return "rotate canvas drag xuanzhuan"
        case .gestureRotateAlt: return "rotate canvas alt option space drag xuanzhuan"
        case .gestureResizeBrush: return "resize brush drag size hardness alt space control option tiaobi daxiao"
        case .gestureEyedropper: return "eyedropper alt option pick quse"
        case .viewFit: return "fit window shihe"
        case .viewActualPixels: return "actual pixels 100%"
        case .viewZoomIn: return "zoom in fangda"
        case .viewZoomOut: return "zoom out suoxiao"
        case .viewFlipHorizontal: return "flip horizontal mirror fanzhuan"
        case .viewFlipVertical: return "flip vertical mirror fanzhuan"
        case .viewRotateLeft: return "rotate left ccw"
        case .viewRotateRight: return "rotate right cw"
        case .viewResetOrientation: return "reset view rotation flip"
        case .viewToggleFullScreen: return "fullscreen quanping"
        case .layerNew: return "new layer xinjian tuceng"
        case .layerNewGroup: return "new group folder zu"
        case .layerGroupActive: return "group layer bianzu"
        case .layerToggleVisible: return "hide show layer visibility"
        case .layerDuplicate: return "duplicate layer fuzhi"
        case .layerRename: return "rename layer chongmingming"
        case .layerMoveUp: return "layer up shangyi"
        case .layerMoveDown: return "layer down xiayi"
        case .layerToggleClipping: return "clipping mask jianqie"
        case .layerToggleAlphaLock: return "alpha lock transparent suoding"
        case .layerLoadAlpha: return "load alpha selection"
        case .layerMergeDown: return "merge down hebing"
        case .layerMergeGroup: return "merge group hebing"
        case .layerMergeVisible: return "merge visible hebing"
        case .layerDelete: return "delete layer shanchu"
        case .layerMaskToggleSolo: return "solo mask preview mengban"
        case .layerMaskToggleEnabled: return "toggle mask disable enable mengban"
        case .selectionDeselect: return "deselect clear selection quxiao xuanqu"
        case .selectionInvert: return "invert selection fanxuan"
        case .selectionRefine: return "feather expand selection yuhua"
        case .editFillForeground: return "fill foreground color tianchong"
        case .editFillBackground: return "fill background color tianchong"
        case .editClearPixels: return "clear delete pixels qingchu"
        case .transformFlipH: return "transform flip horizontal"
        case .transformFlipV: return "transform flip vertical"
        case .transformRotate90: return "transform rotate 90"
        case .editUndo: return "undo chexiao"
        case .editRedo: return "redo chongzuo"
        case .editSearch: return "search find sousuo"
        case .fileNew: return "new canvas xinjian"
        case .fileOpen: return "open import psd dakai"
        case .filePlaceImage: return "place image layer tupian"
        case .fileCanvasProperties: return "canvas properties size dpi"
        case .fileReturnGallery: return "gallery return library zuopinku"
        case .fileSave: return "save baocun"
        case .fileSaveAs: return "save as lingcunwei"
        case .fileExport: return "export png jpeg daochu"
        case .panelToggleInspector: return "inspector sidebar jianchaqi"
        case .panelBrushLibrary: return "brush library bishuku"
        case .panelBrushParams: return "brush parameters studio bishu canshu"
        case .panelReference: return "reference image cankaotu"
        case .panelGradientMap: return "gradient map jianbian yingshe"
        }
    }

    var tool: Tool? {
        switch self {
        case .toolBrush: return .brush
        case .toolSmudge: return .smudge
        case .toolEraser: return .eraser
        case .toolWillow: return .willow
        case .toolBucket: return .bucket
        case .toolGradient: return .gradient
        case .toolPicker: return .picker
        case .toolLasso: return .lasso
        case .toolWand: return .wand
        case .toolMove: return .move
        case .toolLiquify: return .liquify
        case .toolTransform: return .transform
        case .toolHand: return .hand
        case .toolZoom: return .zoom
        default: return nil
        }
    }

    static func forTool(_ tool: Tool) -> ShortcutAction {
        switch tool {
        case .brush: return .toolBrush
        case .smudge: return .toolSmudge
        case .eraser: return .toolEraser
        case .willow: return .toolWillow
        case .bucket: return .toolBucket
        case .gradient: return .toolGradient
        case .picker: return .toolPicker
        case .lasso: return .toolLasso
        case .wand: return .toolWand
        case .move: return .toolMove
        case .liquify: return .toolLiquify
        case .transform: return .toolTransform
        case .hand: return .toolHand
        case .zoom: return .toolZoom
        }
    }
}

enum ShortcutPresetID: String, CaseIterable, Codable {
    case inkstoneDefault
    case leftHanded
    case cspFriendly
    case photoshopFriendly

    var title: String {
        switch self {
        case .inkstoneDefault: return "砚绘默认"
        case .leftHanded: return "左手绘图（右手键盘）"
        case .cspFriendly: return "Clip Studio Paint 习惯"
        case .photoshopFriendly: return "Photoshop 习惯"
        }
    }

    var summary: String {
        switch self {
        case .inkstoneDefault: return "原生砚绘布局，⌃⌥+拖动调笔尖，C 切换透明色"
        case .leftHanded: return "高频工具与 ⌘⌫ 撤销集中在键盘右侧，⌥⌘+拖动适配 Mac 右侧修饰键"
        case .cspFriendly: return "P 画笔、C 透明色、⌥⌘+拖动调笔尖、⇧+空格+拖动旋转画布"
        case .photoshopFriendly: return "经典 Photoshop 键位，⌃⌥+拖动调笔尖，⇧⌘X 液化"
        }
    }

    func bindings() -> [ShortcutAction: ShortcutBinding] {
        var map = Self.baseInkstoneBindings()
        switch self {
        case .inkstoneDefault:
            return map

        case .leftHanded:
            // High-frequency painting, color, view, and undo keys ergonomically clustered on the right half
            // of a Mac ANSI keyboard (Y U I O P H J K L N M [ ] \ ; ' , . / - = + Right ⌘ / Right ⌥).
            map[.toolBrush] = .key(KeyStroke(keyCode: KeyCodeMap.j))
            map[.toolEraser] = .key(KeyStroke(keyCode: KeyCodeMap.k))
            map[.colorToggleTransparent] = .key(KeyStroke(keyCode: KeyCodeMap.l))
            map[.toolPicker] = .key(KeyStroke(keyCode: KeyCodeMap.semicolon))
            map[.eyedropperToggleSampleSource] = .key(KeyStroke(keyCode: KeyCodeMap.semicolon, modifiers: .shift))
            map[.toolSmudge] = .key(KeyStroke(keyCode: KeyCodeMap.u))
            map[.toolWillow] = .key(KeyStroke(keyCode: KeyCodeMap.i))
            map[.toolWillowMode] = .key(KeyStroke(keyCode: KeyCodeMap.i, modifiers: .shift))
            map[.toolBucket] = .key(KeyStroke(keyCode: KeyCodeMap.o))
            map[.toolCycleFill] = .key(KeyStroke(keyCode: KeyCodeMap.o, modifiers: .shift))
            map[.toolMove] = .key(KeyStroke(keyCode: KeyCodeMap.h))
            map[.toolHand] = .key(KeyStroke(keyCode: KeyCodeMap.comma))
            map[.toolLasso] = .key(KeyStroke(keyCode: KeyCodeMap.y))
            map[.toolWand] = .key(KeyStroke(keyCode: KeyCodeMap.n))
            map[.toolLiquify] = .key(KeyStroke(keyCode: KeyCodeMap.m))
            map[.toolZoom] = .key(KeyStroke(keyCode: KeyCodeMap.p))

            map[.colorSwap] = .key(KeyStroke(keyCode: KeyCodeMap.quote))
            map[.colorResetDefault] = .key(KeyStroke(keyCode: KeyCodeMap.quote, modifiers: .shift))

            map[.viewFlipHorizontal] = .key(KeyStroke(keyCode: KeyCodeMap.slash))
            map[.viewFlipVertical] = .key(KeyStroke(keyCode: KeyCodeMap.slash, modifiers: .shift))
            map[.viewRotateLeft] = .key(KeyStroke(keyCode: KeyCodeMap.minus))
            map[.viewRotateRight] = .key(KeyStroke(keyCode: KeyCodeMap.equal))
            map[.layerToggleAlphaLock] = .key(KeyStroke(keyCode: KeyCodeMap.quote, modifiers: .command))

            // Right-hand Undo / Redo using Right ⌘ + ⌫.
            map[.editUndo] = .key(KeyStroke(keyCode: KeyCodeMap.delete, modifiers: .command))
            map[.editRedo] = .key(KeyStroke(keyCode: KeyCodeMap.delete, modifiers: [.command, .shift]))

            // Gestures using Right ⌘ / Right ⌥ / Space / right-side '.' (no left-only Control required!).
            map[.gestureResizeBrush] = .gesture(CanvasGestureTrigger(keyCode: nil, modifiers: [.command, .option]))
            map[.gestureRotate] = .gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.period, modifiers: []))
            map.removeValue(forKey: .gestureRotateAlt)
            return map

        case .cspFriendly:
            map[.toolBrush] = .key(KeyStroke(keyCode: KeyCodeMap.p))
            map[.toolSmudge] = .key(KeyStroke(keyCode: KeyCodeMap.j))
            map[.toolLasso] = .key(KeyStroke(keyCode: KeyCodeMap.m))
            map[.toolMove] = .key(KeyStroke(keyCode: KeyCodeMap.k))
            map[.toolWillow] = .key(KeyStroke(keyCode: KeyCodeMap.v))
            map[.toolWillowMode] = .key(KeyStroke(keyCode: KeyCodeMap.v, modifiers: .shift))
            map[.gestureResizeBrush] = .gesture(CanvasGestureTrigger(keyCode: nil, modifiers: [.command, .option]))
            map[.gestureRotateAlt] = .gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.space, modifiers: .shift))
            return map

        case .photoshopFriendly:
            map[.toolLiquify] = .key(KeyStroke(keyCode: KeyCodeMap.x, modifiers: [.command, .shift]))
            map[.gestureResizeBrush] = .gesture(CanvasGestureTrigger(keyCode: nil, modifiers: [.control, .option]))
            map.removeValue(forKey: .gestureRotateAlt)
            return map
        }
    }

    private static func baseInkstoneBindings() -> [ShortcutAction: ShortcutBinding] {
        [
            // Tools
            .toolBrush: .key(KeyStroke(keyCode: KeyCodeMap.b)),
            .toolSmudge: .key(KeyStroke(keyCode: KeyCodeMap.s)),
            .toolEraser: .key(KeyStroke(keyCode: KeyCodeMap.e)),
            .toolWillow: .key(KeyStroke(keyCode: KeyCodeMap.k)),
            .toolWillowMode: .key(KeyStroke(keyCode: KeyCodeMap.k, modifiers: .shift)),
            .toolBucket: .key(KeyStroke(keyCode: KeyCodeMap.g)),
            .toolCycleFill: .key(KeyStroke(keyCode: KeyCodeMap.g, modifiers: .shift)),
            .toolPicker: .key(KeyStroke(keyCode: KeyCodeMap.i)),
            .eyedropperToggleSampleSource: .key(KeyStroke(keyCode: KeyCodeMap.i, modifiers: .shift)),
            .toolLasso: .key(KeyStroke(keyCode: KeyCodeMap.l)),
            .toolWand: .key(KeyStroke(keyCode: KeyCodeMap.w)),
            .toolMove: .key(KeyStroke(keyCode: KeyCodeMap.v)),
            .toolLiquify: .key(KeyStroke(keyCode: KeyCodeMap.q)),
            .toolTransform: .key(KeyStroke(keyCode: KeyCodeMap.t, modifiers: .command)),
            .toolHand: .key(KeyStroke(keyCode: KeyCodeMap.h)),
            .toolZoom: .key(KeyStroke(keyCode: KeyCodeMap.z)),

            // Brush & Color
            .brushSizeDecrease: .key(KeyStroke(keyCode: KeyCodeMap.leftBracket)),
            .brushSizeIncrease: .key(KeyStroke(keyCode: KeyCodeMap.rightBracket)),
            .brushHardnessDecrease: .key(KeyStroke(keyCode: KeyCodeMap.leftBracket, modifiers: .shift)),
            .brushHardnessIncrease: .key(KeyStroke(keyCode: KeyCodeMap.rightBracket, modifiers: .shift)),
            .colorToggleTransparent: .key(KeyStroke(keyCode: KeyCodeMap.c)),
            .colorSwap: .key(KeyStroke(keyCode: KeyCodeMap.x)),
            .colorResetDefault: .key(KeyStroke(keyCode: KeyCodeMap.d)),

            // Canvas Gestures
            .gesturePan: .gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.space, modifiers: [])),
            .gestureRotate: .gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.r, modifiers: [])),
            .gestureRotateAlt: .gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.space, modifiers: .option)),
            .gestureResizeBrush: .gesture(CanvasGestureTrigger(keyCode: nil, modifiers: [.control, .option])),
            .gestureEyedropper: .gesture(CanvasGestureTrigger(keyCode: nil, modifiers: .option)),

            // View & Canvas
            .viewFit: .key(KeyStroke(keyCode: KeyCodeMap.digit0, modifiers: .command)),
            .viewActualPixels: .key(KeyStroke(keyCode: KeyCodeMap.digit1, modifiers: .command)),
            .viewZoomIn: .key(KeyStroke(keyCode: KeyCodeMap.equal, modifiers: .command)),
            .viewZoomOut: .key(KeyStroke(keyCode: KeyCodeMap.minus, modifiers: .command)),
            .viewFlipHorizontal: .key(KeyStroke(keyCode: KeyCodeMap.f)),
            .viewFlipVertical: .key(KeyStroke(keyCode: KeyCodeMap.f, modifiers: .shift)),
            .viewRotateLeft: .key(KeyStroke(keyCode: KeyCodeMap.comma)),
            .viewRotateRight: .key(KeyStroke(keyCode: KeyCodeMap.period)),
            .viewResetOrientation: .key(KeyStroke(keyCode: KeyCodeMap.backslash)),
            .viewToggleFullScreen: .key(KeyStroke(keyCode: KeyCodeMap.f, modifiers: [.command, .control])),

            // Layers & Masks
            .layerNew: .key(KeyStroke(keyCode: KeyCodeMap.n, modifiers: [.command, .shift])),
            .layerGroupActive: .key(KeyStroke(keyCode: KeyCodeMap.g, modifiers: .command)),
            .layerDuplicate: .key(KeyStroke(keyCode: KeyCodeMap.j, modifiers: .command)),
            .layerMoveUp: .key(KeyStroke(keyCode: KeyCodeMap.rightBracket, modifiers: .command)),
            .layerMoveDown: .key(KeyStroke(keyCode: KeyCodeMap.leftBracket, modifiers: .command)),
            .layerToggleClipping: .key(KeyStroke(keyCode: KeyCodeMap.g, modifiers: [.command, .option])),
            .layerToggleAlphaLock: .key(KeyStroke(keyCode: KeyCodeMap.slash)),
            .layerMergeDown: .key(KeyStroke(keyCode: KeyCodeMap.e, modifiers: .command)),
            .layerMergeVisible: .key(KeyStroke(keyCode: KeyCodeMap.e, modifiers: [.command, .shift])),

            // Selection & Transform
            .selectionDeselect: .key(KeyStroke(keyCode: KeyCodeMap.d, modifiers: .command)),
            .selectionInvert: .key(KeyStroke(keyCode: KeyCodeMap.i, modifiers: [.command, .shift])),
            .editFillForeground: .key(KeyStroke(keyCode: KeyCodeMap.delete, modifiers: .option)),
            .editClearPixels: .key(KeyStroke(keyCode: KeyCodeMap.delete)),

            // File & Edit
            .editUndo: .key(KeyStroke(keyCode: KeyCodeMap.z, modifiers: .command)),
            .editRedo: .key(KeyStroke(keyCode: KeyCodeMap.z, modifiers: [.command, .shift])),
            .editSearch: .key(KeyStroke(keyCode: KeyCodeMap.f, modifiers: .command)),
            .fileNew: .key(KeyStroke(keyCode: KeyCodeMap.n, modifiers: .command)),
            .fileOpen: .key(KeyStroke(keyCode: KeyCodeMap.o, modifiers: .command)),
            .fileReturnGallery: .key(KeyStroke(keyCode: KeyCodeMap.g, modifiers: [.command, .shift])),
            .fileSave: .key(KeyStroke(keyCode: KeyCodeMap.s, modifiers: .command)),
            .fileSaveAs: .key(KeyStroke(keyCode: KeyCodeMap.s, modifiers: [.command, .shift])),
            .fileExport: .key(KeyStroke(keyCode: KeyCodeMap.e, modifiers: [.command, .option, .shift])),

            // Workspace & Panels
            .panelToggleInspector: .key(KeyStroke(keyCode: KeyCodeMap.i, modifiers: [.command, .option])),
            .panelBrushLibrary: .key(KeyStroke(keyCode: KeyCodeMap.b, modifiers: [.command, .shift])),
            .panelBrushParams: .key(KeyStroke(keyCode: KeyCodeMap.b, modifiers: [.command, .option])),
        ]
    }
}

struct ShortcutConfiguration: Codable, Equatable {
    static let currentVersion = 1
    static let defaultsKey = "Inkstone.Shortcuts.v1"

    var version: Int = Self.currentVersion
    var activePreset: ShortcutPresetID = .inkstoneDefault
    var overrides: [ShortcutAction: BindingOverride] = [:]
    var resizeGestureAdjustsHardness: Bool = true
    var digitKeysSetOpacity: Bool = true

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.version <= currentVersion
        else { return Self() }
        return decoded
    }
}

struct ShortcutConflict: Equatable {
    let action: ShortcutAction
    let conflictingAction: ShortcutAction
    let binding: ShortcutBinding
}

enum ShortcutAssignResult: Equatable {
    case assigned
    case rejected(reason: String)
    case conflict([ShortcutAction])
}

/// Central single source of truth for InkStone's keyboard shortcuts, presets, gestures, and conflict resolution.
final class ShortcutStore {
    let defaults: UserDefaults
    private(set) var configuration: ShortcutConfiguration
    private var resolvedBindings: [ShortcutAction: ShortcutBinding] = [:]
    private var gestureTriggerKeyCodes = Set<UInt16>()
    private var observers: [UUID: () -> Void] = [:]

    var activePreset: ShortcutPresetID { configuration.activePreset }
    var hasCustomOverrides: Bool { !configuration.overrides.isEmpty }
    var customOverrideCount: Int { configuration.overrides.count }

    var resizeGestureAdjustsHardness: Bool {
        get { configuration.resizeGestureAdjustsHardness }
        set {
            guard configuration.resizeGestureAdjustsHardness != newValue else { return }
            configuration.resizeGestureAdjustsHardness = newValue
            saveAndNotify()
        }
    }

    var digitKeysSetOpacity: Bool {
        get { configuration.digitKeysSetOpacity }
        set {
            guard configuration.digitKeysSetOpacity != newValue else { return }
            configuration.digitKeysSetOpacity = newValue
            saveAndNotify()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        configuration = ShortcutConfiguration.load(from: defaults)
        rebuildCache()
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func binding(for action: ShortcutAction) -> ShortcutBinding? {
        resolvedBindings[action]
    }

    func keyStroke(for action: ShortcutAction) -> KeyStroke? {
        resolvedBindings[action]?.keyStroke
    }

    func gestureTrigger(for action: ShortcutAction) -> CanvasGestureTrigger? {
        resolvedBindings[action]?.gestureTrigger
    }

    func presetBinding(for action: ShortcutAction) -> ShortcutBinding? {
        configuration.activePreset.bindings()[action]
    }

    func isCustomized(_ action: ShortcutAction) -> Bool {
        configuration.overrides[action] != nil
    }

    func displayString(for action: ShortcutAction) -> String? {
        resolvedBindings[action]?.displayString(for: action)
    }

    func tooltip(_ base: String, for action: ShortcutAction, extra: String? = nil) -> String {
        var parts = [base]
        if let key = displayString(for: action), !key.isEmpty {
            parts.append(key)
        }
        if let extra, !extra.isEmpty {
            parts.append(extra)
        }
        return parts.joined(separator: " ")
    }

    func menuDisplay(for action: ShortcutAction) -> (keyEquivalent: String, modifiers: NSEvent.ModifierFlags, titleSuffix: String) {
        guard let ks = keyStroke(for: action) else { return ("", [], "") }
        if ks.isMenuAccelerator {
            return (ks.keyEquivalent, ks.modifiers.nsFlags, "")
        }
        return ("", [], ks.displayString)
    }

    // MARK: - Validation & Conflict Detection

    private static let reservedKeyChords: [(keyCode: UInt16, mods: ShortcutModifiers, reason: String)] = [
        (KeyCodeMap.q, .command, "⌘Q 为退出应用快捷键，无法重新分配"),
        (KeyCodeMap.h, .command, "⌘H 为隐藏应用快捷键，无法重新分配"),
        (KeyCodeMap.w, .command, "⌘W 为关闭窗口快捷键，无法重新分配"),
        (KeyCodeMap.m, .command, "⌘M 为系统最小化快捷键，无法重新分配"),
        (KeyCodeMap.comma, .command, "⌘, 保留用于打开快捷键设置"),
        (KeyCodeMap.x, .command, "⌘X 保留用于标准剪切操作"),
        (KeyCodeMap.c, .command, "⌘C 保留用于标准复制操作"),
        (KeyCodeMap.v, .command, "⌘V 保留用于标准粘贴操作"),
        (KeyCodeMap.a, .command, "⌘A 保留用于标准全选操作"),
        (KeyCodeMap.space, .command, "⌘空格 为 macOS 聚焦搜索保留快捷键"),
        (KeyCodeMap.space, [.command, .option], "⌥⌘空格 为 macOS 访达搜索保留快捷键"),
        (KeyCodeMap.space, [.command, .control], "⌃⌘空格 为 macOS 表情与符号保留快捷键"),
        (KeyCodeMap.space, .control, "⌃空格 为 macOS 输入法切换保留快捷键"),
        (KeyCodeMap.space, [.control, .option], "⌃⌥空格 为 macOS 输入法切换保留快捷键"),
        (KeyCodeMap.tab, .command, "⌘⇥ 为 macOS 应用切换保留快捷键"),
        (KeyCodeMap.tab, [.command, .shift], "⇧⌘⇥ 为 macOS 应用切换保留快捷键"),
        (KeyCodeMap.escape, [.command, .option], "⌥⌘⎋ 为 macOS 强制退出保留快捷键"),
        (KeyCodeMap.digit3, [.command, .shift], "⇧⌘3 为 macOS 截屏保留快捷键"),
        (KeyCodeMap.digit4, [.command, .shift], "⇧⌘4 为 macOS 截屏保留快捷键"),
        (KeyCodeMap.digit5, [.command, .shift], "⇧⌘5 为 macOS 截屏保留快捷键"),
    ]

    func validate(_ binding: ShortcutBinding, for action: ShortcutAction) -> String? {
        switch (action.kind, binding) {
        case (.canvasGesture, .key):
            return "画布手势只能绑定修饰键或按键加拖动组合"
        case (.command, .gesture), (.tool, .gesture), (.springTool, .gesture):
            return "此命令只能绑定键盘快捷键"

        case (_, .key(let ks)):
            guard KeyCodeMap.isSupportedKeyCode(ks.keyCode) else {
                return "不支持此按键"
            }
            if ks.keyCode == KeyCodeMap.escape && ks.modifiers.isEmpty {
                return "⎋ (Esc) 保留用于取消当前操作"
            }
            if (ks.keyCode == KeyCodeMap.returnKey || ks.keyCode == KeyCodeMap.keypadEnter) && ks.modifiers.isEmpty {
                return "↩ (回车) 保留用于确认输入与自由变换"
            }
            if ks.keyCode == KeyCodeMap.tab && ks.modifiers.subtracting(.shift).isEmpty {
                return "⇥ (Tab) 保留用于界面焦点导航"
            }
            if KeyCodeMap.isArrowKey(ks.keyCode) && ks.modifiers.subtracting(.shift).isEmpty {
                return "方向键保留用于画布微调与列表导航，可搭配 ⌘ 或 ⌥ 使用"
            }
            if let reserved = Self.reservedKeyChords.first(where: { $0.keyCode == ks.keyCode && $0.mods == ks.modifiers }) {
                return reserved.reason
            }
            return nil

        case (.canvasGesture, .gesture(let gt)):
            guard gt.isValid else {
                return "画布手势至少需要一个修饰键或按键"
            }
            if let keyCode = gt.keyCode {
                guard KeyCodeMap.isSupportedKeyCode(keyCode) else { return "不支持此按键" }
                if keyCode == KeyCodeMap.escape {
                    return "⎋ (Esc) 保留用于取消当前手势"
                }
                if keyCode == KeyCodeMap.returnKey || keyCode == KeyCodeMap.keypadEnter {
                    return "↩ (回车) 保留用于确认操作，不能作为画布手势按键"
                }
                if let reserved = Self.reservedKeyChords.first(where: { $0.keyCode == keyCode && $0.mods == gt.modifiers }) {
                    return reserved.reason
                }
            }
            return nil
        }
    }

    private func bindingsConflict(_ a: ShortcutBinding, _ b: ShortcutBinding) -> Bool {
        switch (a, b) {
        case (.key(let ka), .key(let kb)):
            return ka.keyCode == kb.keyCode && ka.modifiers == kb.modifiers
        case (.gesture(let ga), .gesture(let gb)):
            return ga.keyCode == gb.keyCode && ga.modifiers == gb.modifiers
        case (.key(let ks), .gesture(let gt)), (.gesture(let gt), .key(let ks)):
            // A hold-key canvas gesture conflicts with a key shortcut sharing the exact same keyCode + modifiers.
            guard let gKey = gt.keyCode else { return false }
            return ks.keyCode == gKey && ks.modifiers == gt.modifiers
        }
    }

    func conflicts(for binding: ShortcutBinding, excluding action: ShortcutAction) -> [ShortcutAction] {
        var result: [ShortcutAction] = []
        for other in ShortcutAction.allCases where other != action {
            guard let otherBinding = resolvedBindings[other] else { continue }
            if bindingsConflict(binding, otherBinding) {
                result.append(other)
            }
        }
        return result
    }

    func allConflicts() -> [ShortcutConflict] {
        var list: [ShortcutConflict] = []
        let all = ShortcutAction.allCases
        for idx in all.indices {
            let a = all[idx]
            guard let ba = resolvedBindings[a] else { continue }
            for j in (idx + 1)..<all.count {
                let b = all[j]
                guard let bb = resolvedBindings[b] else { continue }
                if bindingsConflict(ba, bb) {
                    list.append(ShortcutConflict(action: a, conflictingAction: b, binding: ba))
                }
            }
        }
        return list
    }

    func conflictingActionsSet() -> Set<ShortcutAction> {
        var set = Set<ShortcutAction>()
        for conflict in allConflicts() {
            set.insert(conflict.action)
            set.insert(conflict.conflictingAction)
        }
        return set
    }

    func conflictingPartners(for action: ShortcutAction) -> [ShortcutAction] {
        guard let current = resolvedBindings[action] else { return [] }
        return conflicts(for: current, excluding: action)
    }

    // MARK: - Mutation & Resolution

    @discardableResult
    func assign(_ binding: ShortcutBinding?, to action: ShortcutAction, force: Bool = false) -> ShortcutAssignResult {
        if let binding {
            if let reason = validate(binding, for: action) {
                return .rejected(reason: reason)
            }
            if !force {
                let hit = conflicts(for: binding, excluding: action)
                if !hit.isEmpty { return .conflict(hit) }
            }
        }
        setOverride(binding, for: action)
        saveAndNotify()
        return .assigned
    }

    func replaceConflicts(assigning binding: ShortcutBinding, to action: ShortcutAction) {
        guard validate(binding, for: action) == nil else { return }
        let hit = conflicts(for: binding, excluding: action)
        for other in hit {
            setOverride(nil, for: other)
        }
        setOverride(binding, for: action)
        saveAndNotify()
    }

    func canSwap(assigning binding: ShortcutBinding, to action: ShortcutAction, with other: ShortcutAction) -> Bool {
        guard validate(binding, for: action) == nil else { return false }
        let existing = resolvedBindings[action]
        if let existing {
            return validate(existing, for: other) == nil
        }
        return true
    }

    @discardableResult
    func swapBinding(assigning binding: ShortcutBinding, to action: ShortcutAction, with other: ShortcutAction) -> Bool {
        guard canSwap(assigning: binding, to: action, with: other) else { return false }
        let previousForAction = resolvedBindings[action]
        // Clear any additional conflicts besides `other`.
        for extra in conflicts(for: binding, excluding: action) where extra != other {
            setOverride(nil, for: extra)
        }
        setOverride(binding, for: action)
        setOverride(previousForAction, for: other)
        saveAndNotify()
        return true
    }

    func reset(_ action: ShortcutAction) {
        guard configuration.overrides[action] != nil else { return }
        configuration.overrides.removeValue(forKey: action)
        saveAndNotify()
    }

    func applyPreset(_ preset: ShortcutPresetID, clearOverrides: Bool = true) {
        configuration.activePreset = preset
        if clearOverrides {
            configuration.overrides.removeAll()
        }
        saveAndNotify()
    }

    func resetAllToActivePreset() {
        configuration.overrides.removeAll()
        configuration.resizeGestureAdjustsHardness = true
        configuration.digitKeysSetOpacity = true
        saveAndNotify()
    }

    // MARK: - JSON Export / Import

    func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(configuration)
    }

    func importJSON(_ data: Data) throws {
        let decoded: ShortcutConfiguration
        do {
            decoded = try JSONDecoder().decode(ShortcutConfiguration.self, from: data)
        } catch {
            throw InkError("快捷键配置文件格式无效，无法导入。")
        }
        guard decoded.version <= ShortcutConfiguration.currentVersion else {
            throw InkError("该快捷键配置由更新版本的砚绘导出，当前版本无法读取。")
        }
        var sanitized = decoded
        // Drop any override that fails validation on this version.
        for (action, override) in decoded.overrides {
            if case .bound(let binding) = override, validate(binding, for: action) != nil {
                sanitized.overrides.removeValue(forKey: action)
            }
        }
        configuration = sanitized
        saveAndNotify()
    }

    // MARK: - Fast Runtime Dispatch (Canvas & KeyDown)

    func isGestureTriggerKey(_ keyCode: UInt16) -> Bool {
        gestureTriggerKeyCodes.contains(keyCode)
    }

    func springZoomKeyCode() -> UInt16? {
        guard let ks = keyStroke(for: .toolZoom), !ks.isMenuAccelerator, ks.modifiers.isEmpty else { return nil }
        return ks.keyCode
    }

    func action(forKeyDown event: NSEvent, canvasOnly: Bool = true) -> ShortcutAction? {
        guard let code = KeyCodeMap.resolvedKeyCode(from: event) else { return nil }
        let mods = ShortcutModifiers(nsFlags: event.modifierFlags)
        var fallbackDeleteMatch: ShortcutAction?

        for action in ShortcutAction.allCases {
            guard let ks = resolvedBindings[action]?.keyStroke else { continue }
            if canvasOnly && ks.isMenuAccelerator { continue }
            guard ks.modifiers == mods else { continue }
            if ks.keyCode == code { return action }
            if code == KeyCodeMap.forwardDelete && ks.keyCode == KeyCodeMap.delete && fallbackDeleteMatch == nil {
                fallbackDeleteMatch = action
            }
        }
        return fallbackDeleteMatch
    }

    /// Resolves the highest-specificity active canvas gesture given held keys and modifiers.
    /// Order-independent: pressing ⌥ then Space OR Space then ⌥ both resolve to `⌥+Space` (specificity 110)
    /// cleanly beating Space pan (100), ⌃⌥ brush resize (20), and ⌥ eyedropper (10).
    func resolveCanvasGesture(
        heldKeyCodes: Set<UInt16>,
        modifiers: ShortcutModifiers,
        toolSupportsBrushResize: Bool = true,
        toolSupportsTempEyedropper: Bool = true
    ) -> ShortcutAction? {
        var bestAction: ShortcutAction?
        var bestScore = -1

        func consider(_ action: ShortcutAction, _ trigger: CanvasGestureTrigger) {
            guard trigger.matches(heldKeyCodes: heldKeyCodes, modifiers: modifiers) else { return }
            let score = trigger.specificity
            if score > bestScore {
                bestScore = score
                bestAction = action
            }
        }

        let gestureActions: [ShortcutAction] = [
            .gestureResizeBrush, .gestureRotate, .gestureRotateAlt, .gesturePan, .gestureEyedropper,
        ]
        for action in gestureActions {
            if action == .gestureResizeBrush && !toolSupportsBrushResize { continue }
            if action == .gestureEyedropper && !toolSupportsTempEyedropper { continue }
            if let trigger = resolvedBindings[action]?.gestureTrigger {
                consider(action, trigger)
            }
        }

        // Spring-loaded zoom tool (e.g. hold Z + drag or Z + ⌥ + click).
        if let zoomKey = springZoomKeyCode() {
            consider(.toolZoom, CanvasGestureTrigger(keyCode: zoomKey, modifiers: []))
        }

        return bestAction
    }

    // MARK: - Search

    func actions(matching query: String, category: ShortcutCategory? = nil, customizedOnly: Bool = false, conflictsOnly: Bool = false) -> [ShortcutAction] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let conflictSet = conflictsOnly ? conflictingActionsSet() : []

        return ShortcutAction.allCases.filter { action in
            if let category, action.category != category { return false }
            if customizedOnly && !isCustomized(action) { return false }
            if conflictsOnly && !conflictSet.contains(action) { return false }
            guard !trimmed.isEmpty else { return true }
            if action.title.lowercased().contains(trimmed) { return true }
            if let sub = action.subtitle?.lowercased(), sub.contains(trimmed) { return true }
            if action.category.title.lowercased().contains(trimmed) { return true }
            if action.searchAliases.lowercased().contains(trimmed) { return true }
            if let disp = displayString(for: action)?.lowercased(), disp.contains(trimmed) { return true }
            if let acc = binding(for: action)?.accessibilityDescription(for: action).lowercased(), acc.contains(trimmed) { return true }
            return false
        }
    }

    // MARK: - Internals

    private func setOverride(_ binding: ShortcutBinding?, for action: ShortcutAction) {
        let base = configuration.activePreset.bindings()[action]
        if binding == base {
            configuration.overrides.removeValue(forKey: action)
        } else if let binding {
            configuration.overrides[action] = .bound(binding)
        } else {
            configuration.overrides[action] = .unbound
        }
    }

    private func rebuildCache() {
        var map = configuration.activePreset.bindings()
        for (action, override) in configuration.overrides {
            switch override {
            case .bound(let b): map[action] = b
            case .unbound: map.removeValue(forKey: action)
            }
        }
        resolvedBindings = map

        var keys = Set<UInt16>()
        for action in ShortcutAction.allCases {
            if let keyCode = map[action]?.gestureTrigger?.keyCode {
                keys.insert(keyCode)
            }
        }
        if let zoomKey = springZoomKeyCode() {
            keys.insert(zoomKey)
        }
        gestureTriggerKeyCodes = keys
    }

    private func saveAndNotify() {
        rebuildCache()
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: ShortcutConfiguration.defaultsKey)
        }
        for handler in observers.values { handler() }
        NotificationCenter.default.post(name: .inkstoneShortcutsDidChange, object: self)
    }
}
