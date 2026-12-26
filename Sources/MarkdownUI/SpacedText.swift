import CoreGraphics
import CoreText
import Foundation

struct SpacedText {
  private static let kern = NSAttributedString.Key(kCTKernAttributeName as String)
  private static let font = NSAttributedString.Key(kCTFontAttributeName as String)
  private static let runDelegate = NSAttributedString.Key(kCTRunDelegateAttributeName as String)

  struct Character {
    let range: NSRange
    let first: Unicode.Scalar
    var isSpace: Bool { first == " " || first == "\u{A0}" || first == "\u{3000}" }
    var isNewline: Bool { CharacterSet.newlines.contains(first) }
    var isTab: Bool { first == "\t" }
    var isTrimmedAtLineEnd: Bool { isNewline || first == " " || isTab || first == "\u{3000}" }
    var isAtom: Bool { first == "\u{FFFC}" }
  }

  let original: NSAttributedString
  let characters: [Character]
  private(set) var tightened: NSAttributedString
  private(set) var cutsAfter: [Int: CGFloat] = [:]
  private(set) var cutsBefore: [Int: CGFloat] = [:]
  private let characterAt: [Int]

  init(_ string: NSAttributedString, tightensPunctuation: Bool) {
    original = string
    tightened = string
    let s = string.string as NSString
    var characters: [Character] = []
    var characterAt = [Int](repeating: 0, count: s.length + 1)
    var at = 0
    while at < s.length {
      let range = s.rangeOfComposedCharacterSequence(at: at)
      for i in at..<NSMaxRange(range) { characterAt[i] = characters.count }
      let first = s.substring(with: range).unicodeScalars.first ?? " "
      characters.append(Character(range: range, first: first))
      at = NSMaxRange(range)
    }
    characterAt[s.length] = characters.count
    self.characters = characters
    self.characterAt = characterAt
    if tightensPunctuation { tighten() }
  }

  func letterSpacing(of character: Int) -> CGFloat {
    tightened.attribute(Self.kern, at: characters[character].range.location, effectiveRange: nil) as? CGFloat ?? 0
  }

  func range(of r: Range<Int>) -> NSRange {
    guard let first = r.first, let last = r.last else { return NSRange() }
    let start = characters[first].range.location
    return NSRange(location: start, length: NSMaxRange(characters[last].range) - start)
  }

  func character(at index: Int) -> Int { characterAt[index] }

  private mutating func tighten() {
    for i in characters.indices.dropLast() {
      guard let a = CJKPunctuation(characters[i].first), let b = CJKPunctuation(characters[i + 1].first) else {
        continue
      }
      if a == .closing, let blank = spareBlank(i, on: .right) {
        cutsAfter[i, default: 0] += blank
      } else if a != .closing, b == .opening, let blank = spareBlank(i + 1, on: .left) {
        cutsAfter[i, default: 0] += blank
        cutsBefore[i + 1] = blank
      }
    }
    guard !cutsAfter.isEmpty else { return }
    let out = NSMutableAttributedString(attributedString: original)
    for (i, cut) in cutsAfter { addKern(-cut, after: i, to: out) }
    tightened = out
  }

  private func spareBlank(_ i: Int, on side: BlankSide) -> CGFloat? {
    guard let value = original.attribute(Self.font, at: characters[i].range.location, effectiveRange: nil) else {
      return nil
    }
    let c = characters[i].first
    let font = FontBook.oneAtATime {
      CTFontCreateForString(value as! CTFont, String(c) as CFString, CFRange(location: 0, length: 1))
    }
    return FullWidthGlyph(c, font: font)?.spareBlank(on: side)
  }

  private func addKern(_ space: CGFloat, after i: Int, to string: NSMutableAttributedString) {
    let range = characters[i].range
    let own = string.attribute(Self.kern, at: range.location, effectiveRange: nil) as? CGFloat ?? 0
    string.addAttribute(Self.kern, value: own + space, range: range)
  }

  func hasGap(after i: Int) -> Bool {
    guard i + 1 < characters.count else { return false }
    let (a, b) = (characters[i], characters[i + 1])
    if a.isNewline || b.isTrimmedAtLineEnd || touchesBoxPadding(i) { return false }
    if a.isSpace { return true }
    if CJKPunctuation.isRepeatedStroke(a.first, b.first) { return false }
    if CJKPunctuation(a.first) == .opening || [.closing, .middle].contains(CJKPunctuation(b.first)) { return false }
    let isCJK = { (c: Unicode.Scalar) in c.isCJKLetter || CJKPunctuation.isAlwaysCJK(c) }
    return isCJK(a.first) || isCJK(b.first)
  }

  func touchesBoxPadding(_ i: Int) -> Bool {
    guard i + 1 < characters.count else { return false }
    let (a, b) = (characters[i], characters[i + 1])
    guard isPadding(a) || isPadding(b) else { return false }
    return box(a) != nil && box(a) == box(b)
  }

  private func box(_ c: Character) -> Int? {
    original.attribute(Attr.boxID, at: c.range.location, effectiveRange: nil) as? Int
  }

  private func isPadding(_ c: Character) -> Bool {
    guard c.isAtom, let atom = atom(c), case .spacer = atom.content else { return false }
    return true
  }

  func atom(at i: Int) -> AtomBox? { atom(characters[i]) }

  private func atom(_ c: Character) -> AtomBox? {
    original.attribute(Attr.atom, at: c.range.location, effectiveRange: nil) as? AtomBox
  }

  func spaced(_ lines: [LineSpacing]) -> NSAttributedString {
    let out = NSMutableAttributedString(attributedString: tightened)
    for line in lines {
      if let cut = cutsAfter[line.lastVisible] { addKern(cut, after: line.lastVisible, to: out) }
      guard line.spacePerGap != 0 else { continue }
      for i in line.gaps {
        if let atom = atom(characters[i]) {
          let delegate = InlineBuilder.delegate(atom, trailingSpace: line.spacePerGap)
          out.addAttribute(Self.runDelegate, value: delegate, range: characters[i].range)
        } else {
          addKern(line.spacePerGap, after: i, to: out)
        }
      }
    }
    return out
  }
}

struct LineSpacing {
  let lastVisible: Int
  var gaps: [Int] = []
  var spacePerGap: CGFloat = 0
}
