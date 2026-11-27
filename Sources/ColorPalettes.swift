import Foundation

enum ColorPickerMode: Int, CaseIterable {
    case wheel, rgb, hsl, lab
    var title: String { ["色环", "RGB", "HSL", "LAB"][rawValue] }
}

enum ColorPalettePreset: Int, CaseIterable {
    case inkstone, nature, grayscale, custom

    var title: String {
        switch self {
        case .inkstone: return "砚绘经典"
        case .nature: return "自然写生"
        case .grayscale: return "灰度明度"
        case .custom: return "自定色板"
        }
    }

    var swatches: [(String, Int)] {
        switch self {
        case .inkstone:
            return [
                ("墨黑", 0x1F2421), ("松烟", 0x364D56), ("暖白", 0xF3EDE1), ("宣纸", 0xE7DFCE),
                ("镉黄", 0xF2BE43), ("藤黄", 0xE39B2D), ("朱砂", 0xD64E51), ("胭脂", 0xA4374C),
                ("紫罗兰", 0x87589B), ("花青", 0x2F4E78), ("群青", 0x395BB2), ("石青", 0x4E86C6),
                ("石绿", 0x299387), ("竹青", 0x5D8F68), ("赭石", 0x93644D), ("焦茶", 0x5B3E31),
            ]
        case .nature:
            return [
                ("晴空", 0x76B3DE), ("湖蓝", 0x3C7FA6), ("深海", 0x1E4663), ("雾灰", 0x98A8B3),
                ("嫩芽", 0xA8C968), ("苔藓", 0x6D8C4A), ("松针", 0x2F5238), ("橄榄", 0x7F7D3E),
                ("向日葵", 0xF5C742), ("杏橙", 0xE88A3E), ("陶土", 0xC45D3B), ("秋枫", 0x8C3626),
                ("沙丘", 0xDCC6A0), ("卡其", 0xB3936A), ("树皮", 0x6F513B), ("岩灰", 0x4E4A45),
            ]
        case .grayscale:
            return [
                ("纯黑", 0x000000), ("90% 灰", 0x1A1A1A), ("80% 灰", 0x333333), ("70% 灰", 0x4D4D4D),
                ("60% 灰", 0x666666), ("50% 灰", 0x808080), ("40% 灰", 0x999999), ("30% 灰", 0xB3B3B3),
                ("20% 灰", 0xCCCCCC), ("10% 灰", 0xE5E5E5), ("5% 灰", 0xF2F2F2), ("纯白", 0xFFFFFF),
                ("冷灰深", 0x3E464D), ("冷灰浅", 0xC8D0D6), ("暖灰深", 0x4C463F), ("暖灰浅", 0xD8D1C7),
            ]
        case .custom:
            return []
        }
    }
}
