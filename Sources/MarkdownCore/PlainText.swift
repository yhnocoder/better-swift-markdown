import Foundation

extension MDBlock {
  public func plainText(reference: (_ label: String, _ target: String?) -> String = { label, _ in label }) -> String {
    guard let text = inlineText else { return "" }
    let units = Array(text.string.utf16)
    return Self.plainText(of: 0..<units.count, inlines, units, text.offsets, reference)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func plainText(
    of range: Range<Int>, _ inlines: [MDInline], _ units: [UInt16], _ offsets: [Int],
    _ reference: (String, String?) -> String
  ) -> String {
    let index = { (source: Int) in offsets.firstIndex { $0 >= source } ?? units.count }
    let written = { (part: Range<Int>) in String(decoding: units[part], as: UTF16.self) }
    var out = ""
    var position = range.lowerBound
    for inline in inlines {
      let start = min(max(position, index(inline.range.lowerBound)), range.upperBound)
      let end = min(max(start, index(inline.range.upperBound)), range.upperBound)
      out += written(position..<start)
      let inner = inline.inner.map {
        min(max(start, index($0.lowerBound)), end)..<min(max(start, index($0.upperBound)), end)
      }
      if case .atom(let atom) = inline.kind {
        out += plainText(of: atom, reference)
      } else {
        out += plainText(of: inner ?? start..<end, inline.children, units, offsets, reference)
      }
      position = end
    }
    return out + written(position..<range.upperBound)
  }

  private static func plainText(of atom: MDAtom, _ reference: (String, String?) -> String) -> String {
    switch atom {
    case .math(let latex, _): latex
    case .image(let image): image.alt
    case .emoji(let name): Emoji.glyph(name) ?? ":\(name):"
    case .ref(let label, let target): reference(label, target)
    case .html: ""
    case .lineBreak: " "
    case .annotation(let text, _, _, _): plainText(ofWords: text, reference)
    }
  }

  private static func plainText(ofWords words: String, _ reference: (String, String?) -> String) -> String {
    let blocks = MarkdownDocument(words).blocks
    guard blocks.count == 1, blocks[0].kind == .paragraph else { return words }
    return blocks[0].plainText(reference: reference)
  }
}
