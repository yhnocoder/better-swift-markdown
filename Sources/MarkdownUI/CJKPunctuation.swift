import CoreGraphics
import CoreText
import Foundation

enum CJKPunctuation {
  case opening
  case closing
  case middle

  init?(_ c: Unicode.Scalar) {
    switch c {
    case "（", "「", "『", "【", "〔", "《", "〈", "〖", "〘", "［", "｛", "“", "‘", "〝": self = .opening
    case "）", "」", "』", "】", "〕", "》", "〉", "〗", "〙", "］", "｝", "”", "’", "〞", "、", "。", "，", "．": self = .closing
    case "：", "；", "！", "？", "・", "·": self = .middle
    default: return nil
    }
  }

  static func isAlwaysCJK(_ c: Unicode.Scalar) -> Bool {
    CJKPunctuation(c) != nil && !["“", "”", "‘", "’", "·"].contains(c)
  }

  static func hangs(_ c: Unicode.Scalar) -> Bool { ["，", "。", "、", "．", ",", "."].contains(c) }

  static func isRepeatedStroke(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
    a == b && ["—", "…", "⋯", "─", "―", "～"].contains(a)
  }
}

enum BlankSide {
  case left, right
}

struct FullWidthGlyph {
  private static let fullWidthRatio: CGFloat = 0.9
  private static let leastBlankRatio: CGFloat = 0.4
  private static let greatestInsetRatio: CGFloat = 0.3
  private let advance: CGFloat
  private let ink: CGRect

  init?(_ c: Unicode.Scalar, font: CTFont) {
    guard c.value <= 0xFFFF else { return nil }
    var unit = UniChar(c.value)
    var glyph = CGGlyph()
    guard CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1) else { return nil }
    advance = CGFloat(CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1))
    ink = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
    guard advance >= Self.fullWidthRatio * CTFontGetSize(font) else { return nil }
  }

  func spareBlank(on side: BlankSide) -> CGFloat? {
    let left = ink.minX
    let right = advance - ink.maxX
    let (blank, opposite) = side == .left ? (left, right) : (right, left)
    guard blank >= Self.leastBlankRatio * advance, opposite <= Self.greatestInsetRatio * advance else { return nil }
    return min(blank, advance / 2)
  }
}

extension Unicode.Scalar {
  var isCJKLetter: Bool {
    switch value {
    case 0x3005...0x3007, 0x3021...0x3029, 0x3040...0x30FA, 0x30FC...0x30FF, 0x3100...0x312F, 0x31A0...0x31FF,
      0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A,
      0x20000...0x3FFFF:
      true
    default: false
    }
  }
}
