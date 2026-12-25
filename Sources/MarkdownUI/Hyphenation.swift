import CoreGraphics
import CoreText
import Foundation

enum Hyphenation {
  private static var locale: CFLocale { Locale(identifier: "en_US") as CFLocale }
  private static let fewestLettersBefore = 2
  private static let fewestLettersAfter = 3

  static func places(in text: SpacedText) -> [Int: CGFloat] {
    guard CFStringIsHyphenationAvailableForLocale(locale) else { return [:] }
    var out: [Int: CGFloat] = [:]
    for word in words(in: text) {
      let start = text.characters[word.lowerBound].range.location
      let last = text.characters[word.upperBound - 1].range
      let range = CFRange(location: start, length: NSMaxRange(last) - start)
      var before = range.location + range.length
      while true {
        let place = CFStringGetHyphenationLocationBeforeIndex(
          text.original.string as CFString, before, range, 0, locale, nil)
        guard place != kCFNotFound, place > range.location else { break }
        let i = text.character(at: place)
        if i - word.lowerBound >= fewestLettersBefore, word.upperBound - i >= fewestLettersAfter {
          out[i] = hyphen(after: i, in: text).width
        }
        before = place
      }
    }
    return out
  }

  static func hyphen(after end: Int, in text: SpacedText) -> PaintedLine {
    let last = text.characters[end - 1].range.location
    var attributes = text.original.attributes(at: last, effectiveRange: nil)
    attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = nil
    return PaintedLine(CTLineCreateWithAttributedString(NSAttributedString(string: "-", attributes: attributes)))
  }

  private static func words(in text: SpacedText) -> [Range<Int>] {
    var out: [Range<Int>] = []
    let isBoundary = { (i: Int) -> Bool in
      let c = text.characters[i]
      return c.isSpace || c.isNewline || c.first.isCJKLetter || CJKPunctuation(c.first) != nil
    }
    for run in text.characters.indices.split(whereSeparator: isBoundary) {
      let isLetter = { (i: Int) in text.characters[i].first.properties.isAlphabetic }
      guard let first = run.first(where: isLetter), let last = run.last(where: isLetter) else { continue }
      let word = first..<last + 1
      let isInCode =
        text.original.attribute(
          Attr.box, at: text.characters[first].range.location, effectiveRange: nil) != nil
      if word.allSatisfy(isLetter), !isInCode { out.append(word) }
    }
    return out
  }
}
